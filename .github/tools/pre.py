"""登録した値の形式を調べ、App Store Connectに入れるか確かめる。値そのものは表示しない"""
import base64, json, os, re, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

def raw(der):                      # 署名をDERからr||s（各32バイト）へ
    i, out = 2, b""
    for _ in range(2):
        n = der[i + 1]
        out += der[i + 2:i + 2 + n].lstrip(b"\0").rjust(32, b"\0")
        i += 2 + n
    return out

def b64(b): return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

def token(kid, iss, path):
    now = int(time.time())
    head = b64(json.dumps({"alg": "ES256", "kid": kid, "typ": "JWT"}).encode())
    body = b64(json.dumps({"iss": iss, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}).encode())
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", path], input=f"{head}.{body}".encode(), capture_output=True, check=True).stdout
    return f"{head}.{body}.{b64(raw(sig))}"

def main():
    e, bad = os.environ, False
    for k, rx in {"TEAM_ID": r"[A-Z0-9]{10}", "KEY_ID": r"[A-Z0-9]{10,}", "BUNDLE_ID": r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+",
                  "ISSUER_ID": r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"}.items():
        v = e.get(k, "")
        if not re.fullmatch(rx, v):
            bad = True
            why = "空" if not v else "名前がそのまま値に入っている" if v == k else "前後に空白がある" if v != v.strip() else f"形が違う（{len(v)}文字）"
            print(f"::error::{k}: {why}")
    path = os.path.join(e["RUNNER_TEMP"], "key.p8")
    with open(os.open(path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600), "w") as f: f.write(e.get("KEY_P8", "").strip() + "\n")
    try:
        if subprocess.run(["openssl", "pkey", "-in", path, "-noout"], capture_output=True).returncode:
            print("::error::KEY_P8: 鍵として読めない（BEGINからENDまで全部必要）"); bad = True
        if bad: sys.exit(1)
        url = "https://api.appstoreconnect.apple.com/v1/apps?" + urllib.parse.urlencode({"filter[bundleId]": e["BUNDLE_ID"], "fields[apps]": "bundleId"})
        try:
            r = urllib.request.urlopen(urllib.request.Request(url, headers={"Authorization": "Bearer " + token(e["KEY_ID"], e["ISSUER_ID"], path)}))
        except urllib.error.HTTPError as x:
            print(f"::error::App Store Connect {x.code}: " + ("KEY_ID・ISSUER_ID・KEY_P8の組み合わせが違うか、鍵が取り消されている" if x.code == 401 else "鍵の権限か契約の同意が足りない"))
            sys.exit(1)
        if not any(a["attributes"]["bundleId"] == e["BUNDLE_ID"] for a in json.load(r)["data"]):
            print("::error::BUNDLE_IDのアプリの枠がApp Store Connectに見つからない"); sys.exit(1)
        print("ok")
    finally: os.remove(path)

if __name__ == "__main__": main()
