# Technical Documentation — MCP Scaffolder Server

**Version:** 1.0.0  
**Protocol:** Model Context Protocol (MCP) 1.x  
**Transport:** stdio (Standard Input/Output)  
**Runtime:** Python 3.10+, Docker  

---

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [Component Reference](#component-reference)
3. [Tool Specifications](#tool-specifications)
4. [Transport & Protocol](#transport--protocol)
5. [Docker Configuration](#docker-configuration)
6. [Claude Code Integration](#claude-code-integration)
7. [Security Model](#security-model)
8. [Error Handling](#error-handling)
9. [Testing](#testing)
10. [Extending the Server](#extending-the-server)
11. [Known Limitations](#known-limitations)
12. [Dependency Reference](#dependency-reference)

---

## Architecture Overview

```
┌────────────────────────────────────────────────────────────┐
│                      Claude Code (CLI)                     │
│                     MCP Client Process                     │
└────────────────────┬───────────────────────────────────────┘
                     │  JSON-RPC 2.0 over stdio
                     ▼
┌────────────────────────────────────────────────────────────┐
│              Docker Container: mcp-scaffolder              │
│                                                            │
│   ┌──────────────────────────────────────────────────┐    │
│   │              server.py (FastMCP)                 │    │
│   │                                                  │    │
│   │   ┌────────────────┐  ┌────────────────────┐    │    │
│   │   │ scaffold_project│  │  list_templates    │    │    │
│   │   │   (Tool #1)    │  │    (Tool #2)        │    │    │
│   │   └────────┬───────┘  └────────┬───────────┘    │    │
│   │            │                   │                 │    │
│   │            └─────────┬─────────┘                 │    │
│   │                      ▼                           │    │
│   │              File System (WORKDIR /app)          │    │
│   └──────────────────────────────────────────────────┘    │
└────────────────────────────────────────────────────────────┘
```

### Key architectural decisions

**stdio transport (not HTTP):** For local development, stdio is simpler and more reliable. The Docker container's stdin/stdout are piped directly to Claude Code's process. No port binding, no authentication surface, no network exposure.

**Docker containerization:** Isolates the server from the host filesystem. The container only writes to `/app` by default — your home directory is never exposed unless you explicitly mount it.

**FastMCP framework:** Handles JSON-RPC 2.0 message parsing, tool schema generation from Python type annotations, and error serialization. You write Python functions; FastMCP handles the protocol.

---

## Component Reference

### `server.py`

The main server file. Contains all tool definitions and the FastMCP server instance.

| Symbol | Type | Description |
|--------|------|-------------|
| `mcp` | `FastMCP` | Server instance, named `"project-scaffolder"` |
| `TEMPLATES` | `dict` | Nested dict of language → files/dirs templates |
| `scaffold_project` | MCP Tool | Creates a new project directory structure |
| `list_templates` | MCP Tool | Returns all available templates as JSON |

### `Dockerfile`

Single-stage build based on `python:3.12-slim`.

| Instruction | Purpose |
|-------------|---------|
| `WORKDIR /app` | All server files and generated output go here |
| `COPY requirements.txt .` | Copied before server code for layer caching |
| `ENV PYTHONUNBUFFERED=1` | **Critical** — disables Python's stdout buffer |
| `CMD ["python", "server.py"]` | Starts the server, reads from stdin |

### `requirements.txt`

```
mcp[cli]>=1.25,<2
```

Pinned below v2.0 because the MCP Python SDK v2.0 is changing the transport layer. Upgrade deliberately, not automatically.

---

## Tool Specifications

### `scaffold_project`

Creates a new project directory with starter files based on a language template.

**Input schema:**

| Parameter | Type | Required | Validation |
|-----------|------|----------|------------|
| `name` | `string` | Yes | Must not contain `..`, `/`, or `\` |
| `language` | `string` | Yes | Must be one of: `python`, `node`, `go` (case-insensitive) |

**Output schema (JSON string):**

```json
// Success
{
  "status": "created",
  "path": "/app/my-project",
  "language": "python",
  "files": ["main.py", "requirements.txt", "README.md", ".gitignore"],
  "directories": ["tests"]
}

// Error — bad language
{
  "error": "Unsupported language: rust",
  "supported": ["python", "node", "go"]
}

// Error — directory exists
{
  "error": "Directory already exists: my-project"
}

// Error — invalid name
{
  "error": "Invalid project name"
}
```

**Side effects:** Creates files and directories on the server's filesystem (inside the Docker container at `/app/<name>`).

---

### `list_templates`

Returns all available templates and their file/directory contents. No parameters.

**Output schema (JSON string):**

```json
{
  "python": {
    "files": ["main.py", "requirements.txt", "README.md", ".gitignore"],
    "directories": ["tests"]
  },
  "node": {
    "files": ["index.js", "package.json", "README.md", ".gitignore"],
    "directories": []
  },
  "go": {
    "files": ["main.go", "go.mod", "README.md", ".gitignore"],
    "directories": ["cmd", "internal"]
  }
}
```

**Side effects:** None.

---

## Transport & Protocol

### JSON-RPC 2.0 over stdio

Claude Code communicates with the MCP server using [JSON-RPC 2.0](https://www.jsonrpc.org/specification) messages written to and read from standard input/output.

**Message flow:**

```
Claude Code                         server.py
     │                                  │
     │── initialize ──────────────────▶ │
     │◀─ initialized ─────────────────  │
     │                                  │
     │── tools/list ─────────────────▶  │
     │◀─ {tools: [...]} ──────────────  │
     │                                  │
     │── tools/call ─────────────────▶  │
     │   {name: "scaffold_project",     │
     │    arguments: {name, language}}  │
     │◀─ {content: [{type: "text",  ─   │
     │    text: "{...json...}"}]}       │
```

**Critical constraint:** stdout is exclusively reserved for JSON-RPC messages. Any `print()` or other stdout output will corrupt the stream. All logging must use `sys.stderr`.

### Transport initialization

When Claude Code runs `docker run -i --rm mcp-scaffolder`, it:

1. Spawns the container process
2. Attaches its own stdin/stdout to the container's stdin/stdout
3. Sends an `initialize` JSON-RPC message
4. The server responds with its capabilities
5. Claude Code calls `tools/list` to discover available tools
6. Normal tool calls proceed from there

---

## Docker Configuration

### Build

```bash
docker build -t mcp-scaffolder .
```

### Run (standalone test)

```bash
# Interactive — server waits for JSON-RPC input on stdin
docker run -i mcp-scaffolder
```

### Run with host filesystem mount

If you want generated projects to appear on your host machine:

```bash
docker run -i --rm \
  -v "$(pwd)/projects:/app/projects" \
  mcp-scaffolder
```

> ⚠️ The server writes to `os.getcwd()` which is `/app`. With the mount above, files created as `/app/projects/<name>` will appear on the host at `./projects/<name>`. Without a mount, generated files exist only inside the container.

### Environment variables

| Variable | Default | Description |
|----------|---------|-------------|
| `PYTHONUNBUFFERED` | `1` (set in Dockerfile) | Disables Python stdout buffering |

---

## Claude Code Integration

### Registration

```bash
claude mcp add scaffolder -- docker run -i --rm mcp-scaffolder
```

This registers the command `docker run -i --rm mcp-scaffolder` under the name `scaffolder`. Claude Code will spawn this command whenever it needs to connect to the server.

### With filesystem mount

```bash
claude mcp add scaffolder -- docker run -i --rm \
  -v "$(pwd)/projects:/app/projects" \
  mcp-scaffolder
```

### Management commands

```bash
claude mcp list              # Show all registered servers
claude mcp remove scaffolder # Deregister the server
```

### Verification (inside Claude Code)

```
/mcp
```

Should show `scaffolder` as connected with 2 tools available.

### Example prompts

```
Create a new Python project called "data-pipeline"
What project templates are available?
Scaffold a Go service called "auth-service"
Make me a Node project named "webhook-handler"
```

---

## Security Model

### Threat model

The MCP server executes code on behalf of an LLM. If an attacker can influence what the LLM sees (prompt injection), they may be able to influence what the server does.

### Implemented mitigations

**1. Path traversal prevention**

```python
if ".." in name or "/" in name or "\\" in name:
    return json.dumps({"error": "Invalid project name"})
```

Prevents inputs like `name="../../etc/passwd"` from escaping the intended working directory.

**2. Input allowlist**

Language is checked against a known-good list before use:

```python
if language not in TEMPLATES:
    return json.dumps({"error": f"Unsupported language: {language}", ...})
```

**3. Container isolation**

The server runs inside a Docker container. By default:
- No host filesystem is mounted
- No network access is required or exposed
- The process runs as the container's default user (not root in `slim` images)

**4. Existence check before write**

```python
if os.path.exists(base_path):
    return json.dumps({"error": f"Directory already exists: {name}"})
```

Prevents overwriting existing directories.

### Known residual risks

| Risk | Severity | Notes |
|------|----------|-------|
| Prompt injection via LLM context | Medium | If untrusted content enters the LLM's context window, it could influence tool calls. Mitigated by input validation but not eliminated. |
| Container escape | Low | Requires a kernel-level vulnerability. Not specific to MCP. |
| Resource exhaustion | Low | A tool call could create many files if called in a loop. No rate limiting is implemented. |

### What this server does NOT do

- Does not make outbound network requests
- Does not read existing files from the host
- Does not execute arbitrary shell commands
- Does not accept connections from the network

---

## Error Handling

### Tool-level errors

All tool functions return JSON strings. Errors are returned as JSON objects with an `"error"` key rather than raising Python exceptions. This is intentional — Python exceptions propagate up through FastMCP and appear as MCP protocol errors, which are harder for the LLM to reason about. Returning structured error JSON lets the LLM understand what went wrong and potentially retry with corrected inputs.

```python
# ✅ Preferred — LLM-readable error
return json.dumps({"error": "Directory already exists: my-project"})

# ❌ Avoid — becomes a protocol error
raise ValueError("Directory already exists")
```

### Protocol-level errors

FastMCP handles JSON-RPC protocol errors (malformed messages, unknown methods, etc.) automatically and returns appropriate error responses.

### Logging

All server-side logging uses `stderr` to avoid corrupting the JSON-RPC stream:

```python
print(f"Scaffolded {language} project: {name}", file=sys.stderr)
```

---

## Testing

### Unit tests

MCP tools are plain Python functions. Test them directly:

```python
# tests/test_tools.py
import json
import os
import pytest
from server import scaffold_project, list_templates


def test_scaffold_python(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    result = json.loads(scaffold_project("my-app", "python"))
    assert result["status"] == "created"
    assert result["language"] == "python"
    assert "main.py" in result["files"]
    assert (tmp_path / "my-app" / "main.py").exists()


def test_scaffold_invalid_language(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    result = json.loads(scaffold_project("my-app", "rust"))
    assert "error" in result
    assert "supported" in result


def test_path_traversal_blocked(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    result = json.loads(scaffold_project("../../etc/evil", "python"))
    assert "error" in result


def test_duplicate_project(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    scaffold_project("my-app", "python")
    result = json.loads(scaffold_project("my-app", "python"))
    assert "error" in result


def test_list_templates():
    result = json.loads(list_templates())
    assert "python" in result
    assert "node" in result
    assert "go" in result
```

### Integration test with MCP Inspector

```bash
npx @modelcontextprotocol/inspector python server.py
# Opens a web UI at http://localhost:5173
```

### Docker smoke test

```bash
docker build -t mcp-scaffolder .
echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"test","version":"0.0.1"}}}' \
  | docker run -i --rm mcp-scaffolder
```

---

## Extending the Server

### Adding a new tool

```python
@mcp.tool()
def check_outdated(project_path: str) -> str:
    """Check a Python project for outdated dependencies.
    
    Args:
        project_path: Path to the project directory (must contain requirements.txt)
    """
    # Validate input
    if ".." in project_path or not os.path.isdir(project_path):
        return json.dumps({"error": "Invalid project path"})
    
    req_file = os.path.join(project_path, "requirements.txt")
    if not os.path.exists(req_file):
        return json.dumps({"error": "No requirements.txt found"})
    
    # Your logic here
    return json.dumps({"status": "ok", "outdated": []})
```

Key rules for new tools:
- Always validate inputs before use
- Return JSON strings (not dicts)
- Log to `sys.stderr` not `sys.stdout`
- Write clear docstrings — the LLM uses them to decide when to call your tool
- Never return sensitive information (file paths outside the project, system info, etc.)

### Adding a new template

```python
TEMPLATES["rust"] = {
    "files": {
        "main.rs": 'fn main() {\n    println!("Hello, world!");\n}\n',
        "Cargo.toml": '[package]\nname = "{name}"\nversion = "0.1.0"\nedition = "2021"\n',
        "README.md": "# {name}\n\nA Rust project.\n",
        ".gitignore": "target/\n",
    },
    "dirs": ["src"],
}
```

---

## Known Limitations

| Limitation | Details | Workaround |
|------------|---------|------------|
| Generated files inside container | Without a volume mount, files exist only in the container | Mount a host directory with `-v` |
| No template customization | Templates are hardcoded in `TEMPLATES` | Fork and add your own template entries |
| No subdirectory projects | `name` becomes a top-level directory; no nesting | Use flat names and organize manually |
| No undo | No way to delete a project via MCP | Delete the directory manually on the host |
| Python SDK v2 incompatibility | The `>=1.25,<2` pin will require a migration when you need v2 features | Check FastMCP release notes before upgrading |

---

## Dependency Reference

| Package | Version | License | Purpose |
|---------|---------|---------|---------|
| `mcp[cli]` | `>=1.25,<2` | MIT | MCP Python SDK + FastMCP framework |
| Python | `3.10+` | PSF | Runtime |
| Docker | Any recent | Apache 2.0 | Containerization |
| Node.js | `20+` | MIT | Required by Claude Code |

### MCP SDK extras

`mcp[cli]` installs the core SDK plus the CLI tools including `mcp dev` (runs the Inspector locally without `npx`).

---

*Generated for mcp-scaffolder v1.0.0 · MIT License*
