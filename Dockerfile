FROM python:3.12-slim

WORKDIR /app

# Install dependencies first (layer caching)
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Copy server code
COPY server.py .

# Critical: prevents Python from buffering stdout.
# Without this, the MCP client may hang waiting for responses
# that are sitting in a buffer — works fine locally, breaks in Docker.
ENV PYTHONUNBUFFERED=1

# The server reads from stdin and writes to stdout (stdio transport)
CMD ["python", "server.py"]
