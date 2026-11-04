import base64, json, sys

# Prints "<identity>\t<email>\t<plan>" for a Codex auth.json. Never prints tokens.
def field(value):
    return value if isinstance(value, str) else ""

def label(value):
    return " ".join(field(value).split()) or "-"

def claims_of(token):
    try:
        part = token.split(".")[1]
        value = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
        return value if isinstance(value, dict) else {}
    except Exception:
        return {}

try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise ValueError
except Exception:
    sys.exit(1)

tokens = data.get("tokens")
tokens = tokens if isinstance(tokens, dict) else {}
key = field(data.get("OPENAI_API_KEY"))
if key and (data.get("auth_mode") == "apikey" or not tokens):
    line = "apikey:%s\tAPI key\t-" % key[-8:]
else:
    claims = claims_of(field(tokens.get("id_token")))
    auth = claims.get("https://api.openai.com/auth")
    auth = auth if isinstance(auth, dict) else {}
    user = field(auth.get("chatgpt_user_id")) or field(auth.get("user_id")) or field(claims.get("sub"))
    account = field(auth.get("chatgpt_account_id")) or field(tokens.get("account_id"))
    if not user and not account:
        sys.exit(1)
    line = "chatgpt:%s:%s\t%s\t%s" % (user, account, label(claims.get("email")), label(auth.get("chatgpt_plan_type")))
sys.stdout.buffer.write((line + "\n").encode("utf-8"))
