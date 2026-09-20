import requests

instances = [
    "https://co.wuk.sh",
    "https://cobalt.q-n.rs",
    "https://api.cobalt.best",
    "https://cobalt.tools",
    "https://api.cobalt.tools",
    "https://cobalt.kavin.rocks"
]

for url in instances:
    api = f"{url}/api/json" if "api" not in url else url
    if not api.endswith("/api/json"): api += "/api/json"
    try:
        res = requests.post(api, json={
            "url": "https://www.youtube.com/watch?v=7wtfhZwyrcc",
            "isAudioOnly": True
        }, headers={"Accept": "application/json", "Content-Type": "application/json"}, timeout=3)
        print(f"{url}: {res.status_code}")
    except Exception as e:
        print(f"{url}: Failed")
