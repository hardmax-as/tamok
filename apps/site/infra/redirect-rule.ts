import { Resource } from "alchemy";

export interface DynamicRedirectRuleProps {
  zoneId: string;
  description: string;
  expression: string;
  targetExpression: string;
  statusCode: 301 | 302 | 303 | 307 | 308;
  preserveQueryString: boolean;
}

export interface DynamicRedirectRuleOutput extends DynamicRedirectRuleProps {
  rulesetId: string;
  ruleId: string;
}

export interface CloudflareDynamicRedirectPayload {
  action: "redirect";
  description: string;
  expression: string;
  enabled: true;
  action_parameters: {
    from_value: {
      target_url: { expression: string };
      status_code: 301 | 302 | 303 | 307 | 308;
      preserve_query_string: boolean;
    };
  };
}

interface CloudflareRuleEntry {
  id: string;
  description?: string;
}

interface CloudflareRulesetResponse {
  success?: boolean;
  errors?: Array<{ code?: number; message?: string }>;
  result?: {
    id: string;
    rules?: CloudflareRuleEntry[];
  };
}

/**
 * Pure Cloudflare Rulesets payload for a dynamic URL redirect rule that preserves path and query
 * using `target_url.expression`. Works around Alchemy 0.94.0's built-in `RedirectRule`, which
 * generates invalid `starts_with` infix syntax and static `target_url.value` payloads.
 */
export function buildDynamicRedirectRulePayload(
  props: Pick<
    DynamicRedirectRuleProps,
    "description" | "expression" | "targetExpression" | "statusCode" | "preserveQueryString"
  >,
): CloudflareDynamicRedirectPayload {
  return {
    action: "redirect",
    description: props.description,
    expression: props.expression,
    enabled: true,
    action_parameters: {
      from_value: {
        target_url: { expression: props.targetExpression },
        status_code: props.statusCode,
        preserve_query_string: props.preserveQueryString,
      },
    },
  };
}

async function cfRequest(
  token: string,
  method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE",
  path: string,
  body?: unknown,
): Promise<{ status: number; data: CloudflareRulesetResponse }> {
  const response = await fetch(`https://api.cloudflare.com/client/v4${path}`, {
    method,
    headers: {
      authorization: `Bearer ${token}`,
      "content-type": "application/json",
    },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  });
  const data = (await response.json()) as CloudflareRulesetResponse;
  return { status: response.status, data };
}

function formatCfError(action: string, status: number, data: CloudflareRulesetResponse): Error {
  const detail = (data.errors ?? []).map((e) => `${e.code ?? "?"}: ${e.message ?? "unknown"}`).join(", ");
  return new Error(`Cloudflare ${action} failed (HTTP ${status}): ${detail || "unknown error"}`);
}

function requireToken(): string {
  const token = process.env["CLOUDFLARE_API_TOKEN"];
  if (!token) {
    throw new Error("CLOUDFLARE_API_TOKEN is required for DynamicRedirectRule");
  }
  return token;
}

export const DynamicRedirectRule = Resource(
  "tamok::CloudflareDynamicRedirectRule",
  async function (this, _id: string, props: DynamicRedirectRuleProps): Promise<DynamicRedirectRuleOutput> {
    const token = requireToken();
    const entrypoint = `/zones/${props.zoneId}/rulesets/phases/http_request_dynamic_redirect/entrypoint`;

    if (this.phase === "delete") {
      const existing = this.output;
      if (existing?.rulesetId && existing.ruleId) {
        const res = await cfRequest(
          token,
          "DELETE",
          `/zones/${props.zoneId}/rulesets/${existing.rulesetId}/rules/${existing.ruleId}`,
        );
        if (res.status !== 404 && (!res.data.success || res.status >= 400)) {
          throw formatCfError("delete redirect rule", res.status, res.data);
        }
      }
      return this.destroy();
    }

    const payload = buildDynamicRedirectRulePayload(props);
    const current = await cfRequest(token, "GET", entrypoint);
    if (current.status === 404) {
      const created = await cfRequest(token, "PUT", entrypoint, {
        name: "default",
        kind: "zone",
        phase: "http_request_dynamic_redirect",
        rules: [payload],
      });
      if (!created.data.success || !created.data.result) {
        throw formatCfError("create redirect entrypoint", created.status, created.data);
      }
      const ruleId = created.data.result.rules?.at(-1)?.id;
      if (!ruleId) {
        throw new Error("Cloudflare created redirect entrypoint without a rule ID");
      }
      return { ...props, rulesetId: created.data.result.id, ruleId };
    }

    if (!current.data.success || !current.data.result) {
      throw formatCfError("read redirect entrypoint", current.status, current.data);
    }

    const rulesetId = current.data.result.id;
    const rules = current.data.result.rules ?? [];
    const trackedId = this.output?.ruleId;
    const matched =
      (trackedId ? rules.find((r) => r.id === trackedId) : undefined) ??
      rules.find((r) => r.description === props.description);

    if (matched) {
      const updated = await cfRequest(
        token,
        "PATCH",
        `/zones/${props.zoneId}/rulesets/${rulesetId}/rules/${matched.id}`,
        payload,
      );
      if (!updated.data.success) {
        throw formatCfError("update redirect rule", updated.status, updated.data);
      }
      return { ...props, rulesetId, ruleId: matched.id };
    }

    const added = await cfRequest(
      token,
      "POST",
      `/zones/${props.zoneId}/rulesets/${rulesetId}/rules`,
      payload,
    );
    if (!added.data.success || !added.data.result) {
      throw formatCfError("add redirect rule", added.status, added.data);
    }
    const createdRule =
      added.data.result.rules?.find((r) => r.description === props.description) ??
      added.data.result.rules?.at(-1);
    if (!createdRule) {
      throw new Error("Cloudflare added redirect rule without returning a rule ID");
    }
    return { ...props, rulesetId, ruleId: createdRule.id };
  },
);
