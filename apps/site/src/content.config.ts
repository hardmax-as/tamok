import { defineCollection } from "astro:content";
import { glob } from "astro/loaders";
import { z } from "astro/zod";

const docs = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/docs" }),
  schema: z.object({
    title: z.string(),
    description: z.string(),
    section: z.enum([
      "start-here",
      "workspace",
      "agents",
      "terminal-review",
      "iphone-remote",
      "security-benchmarks",
    ]),
    order: z.number().int().min(0),
    eyebrow: z.string().optional(),
    badge: z.string().optional(),
    popular: z.boolean().optional(),
    popularDesc: z.string().optional(),
    keywords: z.array(z.string()).optional(),
    showInstallCards: z.boolean().optional(),
    media: z.enum(["workspace", "iphone-inbox", "iphone-chat", "iphone-changes", "pair"]).optional(),
  }),
});

export const collections = { docs };
