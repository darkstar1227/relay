import json, os
base_url = os.environ["RELAY_RUN_BASE_URL"]
token = os.environ["RELAY_RUN_TOKEN"]
model = os.environ.get("RELAY_RUN_MODEL", "")
subagent_model = os.environ.get("RELAY_RUN_SUBAGENT_MODEL", "")
discover = os.environ.get("RELAY_RUN_DISCOVER", "")
fast_model = os.environ.get("RELAY_RUN_FAST_MODEL", "")
env = {"ANTHROPIC_BASE_URL": base_url, "ANTHROPIC_AUTH_TOKEN": token}
if model:
    env["ANTHROPIC_MODEL"] = model
if subagent_model:
    env["CLAUDE_CODE_SUBAGENT_MODEL"] = subagent_model
# A fast model means a non-Anthropic backend: point the Claude Code opus/sonnet/haiku
# aliases and background requests at models the gateway actually serves.
if fast_model:
    env["ANTHROPIC_DEFAULT_HAIKU_MODEL"] = fast_model
    env["ANTHROPIC_SMALL_FAST_MODEL"] = fast_model
    if model:
        env["ANTHROPIC_DEFAULT_OPUS_MODEL"] = model
        env["ANTHROPIC_DEFAULT_SONNET_MODEL"] = model
if discover == "1":
    env["CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY"] = "1"
with open(os.environ["RELAY_RUN_SETTINGS_FILE"], "w") as f:
    json.dump({"env": env}, f)
