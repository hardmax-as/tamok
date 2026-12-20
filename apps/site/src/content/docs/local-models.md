---
title: Local Models
description: Discover, inspect, and launch local LLMs running on Ollama, LM Studio, MLX LM, and llama.cpp directly from Tamok Workspace and Local Host Setup.
section: agents
order: 4
keywords: [local models, ollama, lm studio, mlx, llama.cpp, local llm, offline, private]
---

Tamok treats local open-weight models as first-class citizens alongside cloud coding agents. If you run local inference on Apple Silicon or a Linux workstation, Tamok discovers your local servers automatically on loopback (`127.0.0.1`) with zero cloud traffic.

## Supported local runtimes

| Runtime | Default loopback endpoint | Discovery &amp; launch |
|---|---|---|
| **Ollama** | `http://127.0.0.1:11434` | Lists pulled models and running VRAM instances |
| **LM Studio** | `http://127.0.0.1:1234` | Reads OpenAI-compatible loaded models |
| **MLX LM** | `http://127.0.0.1:8080` | Detects Apple Silicon MLX model server |
| **`llama.cpp` server** | `http://127.0.0.1:8081` | Discovers local `llama-server` models |

## 1-click Run launcher

Open **Local Host Setup → Local models** (or inspect detected runtimes in Workspace) to see which local inference servers are online and which models are available:

- Click **Run** next to a discovered model to start a local interactive session in the focused worktree.
- Pair local endpoints with agent CLIs such as **OpenCode**, **Pi**, **Aider**, or **Goose** inside persistent rosta tabs so long local runs survive Workspace updates and remain watchable from iPhone.
- All probes strictly target `127.0.0.1` loopback endpoints with short timeouts and bounded JSON response caps.
