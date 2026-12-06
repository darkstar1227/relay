import base64, json, sys
# Print "<identity>\t<email>\t<method>" for an agy (Antigravity CLI) login: the raw
# Keychain value, "go-keyring-base64:<base64 JSON>" or plain JSON. Exit 1 when it
# holds no usable login. Never prints tokens.
try:
    raw = open(sys.argv[1], encoding="utf-8").read().strip()
    prefix = "go-keyring-base64:"
    if raw.startswith(prefix):
        raw = base64.b64decode(raw[len(prefix):], validate=True).decode("utf-8")
    data = json.loads(raw)
    token = data.get("token") or {}
    email = (data.get("id_token_email") or "").strip()
    if not isinstance(token, dict) or not (token.get("refresh_token") or token.get("access_token")) or not email:
        sys.exit(1)
    method = (data.get("auth_method") or "").strip() or "-"
    print("google:%s\t%s\t%s" % (email.lower(), email, method))
except SystemExit:
    raise
except Exception:
    sys.exit(1)
