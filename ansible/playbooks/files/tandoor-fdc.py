#!/usr/bin/env python3
# Run by playbooks/tandoor-nutrition.yml inside CT 102 (not the Tandoor
# container). Asks Tandoor to fill in each food's nutrients from USDA
# FoodData Central, through Tandoor's own API (POST /api/food/<id>/fdc/).
# Foods come from TANDOOR_FOODS ([[id, fdc_id], ...]); the API token from
# TANDOOR_TOKEN. Stops at the USDA rate limit; running again picks up the rest.
import json
import os
import sys
import time
import urllib.error
import urllib.request

base = os.environ.get("TANDOOR_URL", "http://127.0.0.1")
token = os.environ["TANDOOR_TOKEN"]
foods = json.loads(os.environ["TANDOOR_FOODS"])
done, failed, limited = 0, [], False
for food_id, fdc_id in foods:
    req = urllib.request.Request(
        f"{base}/api/food/{food_id}/fdc/",
        data=json.dumps({"fdc_id": fdc_id}).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=60):
            done += 1
    except urllib.error.HTTPError as e:
        if e.code == 429:
            limited = True
            break
        failed.append({"food": food_id, "fdc_id": fdc_id, "status": e.code})
    except (urllib.error.URLError, TimeoutError) as e:
        failed.append({"food": food_id, "fdc_id": fdc_id, "status": str(e)})
    time.sleep(0.5)
print(json.dumps({"done": done, "failed": failed, "rate_limited": limited, "left": len(foods) - done - len(failed)}))
sys.exit(0)
