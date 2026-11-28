import json
import time
import urllib.error
import urllib.request

gateway = "http://trino-gateway:8080"
backends = {
    "trino-a": "http://trino:8080",
    "trino-b": "http://trino-b:8080",
}


def request(path, payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    headers = {"Content-Type": "application/json"}
    return urllib.request.urlopen(
        urllib.request.Request(gateway + path, data=data, headers=headers),
        timeout=8,
    )


with request("/gateway/backend/all") as response:
    names = {backend["name"] for backend in json.load(response)}

for name, address in backends.items():
    if name not in names:
        with request(
            "/gateway/backend/modify/add",
            {
                "name": name,
                "proxyTo": address,
                "routingGroup": "adhoc",
                "active": True,
            },
        ):
            print(f"Registered {name}", flush=True)

for attempt in range(30):
    try:
        with request("/trino-gateway/readyz"):
            break
    except urllib.error.HTTPError:
        time.sleep(2)
else:
    raise SystemExit("Trino Gateway did not become ready")
