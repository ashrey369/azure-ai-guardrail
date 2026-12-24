"""AI guardrail API: screens a message with Azure AI Content Safety before storing it.

Authentication is keyless: the Function's managed identity calls Content Safety and
Cosmos DB through Microsoft Entra ID. No keys or connection strings are used.
"""
import json
import logging
import os
import uuid
from datetime import datetime, timezone

import azure.functions as func
import requests
from azure.ai.contentsafety import ContentSafetyClient
from azure.ai.contentsafety.models import AnalyzeTextOptions
from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)

MAX_CHARS = 1000  # one Content Safety text record; keeps free-tier usage predictable
SEVERITY_THRESHOLD = int(os.environ.get("SEVERITY_THRESHOLD", "4"))
PROMPT_SHIELDS_API_VERSION = "2024-09-01"
TOKEN_SCOPE = "https://cognitiveservices.azure.com/.default"

_credential = None
_safety = None
_container = None


def _clients():
    """Create clients once per instance and reuse them across invocations."""
    global _credential, _safety, _container
    if _credential is None:
        _credential = DefaultAzureCredential()
        _safety = ContentSafetyClient(os.environ["CONTENT_SAFETY_ENDPOINT"], _credential)
        cosmos = CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=_credential)
        _container = cosmos.get_database_client(os.environ["COSMOS_DATABASE"]).get_container_client(
            os.environ["COSMOS_CONTAINER"]
        )
    return _credential, _safety, _container


def shield_prompt(credential, text: str) -> bool:
    """Call Prompt Shields. Returns True when a jailbreak or injection attack is detected."""
    endpoint = os.environ["CONTENT_SAFETY_ENDPOINT"].rstrip("/")
    token = credential.get_token(TOKEN_SCOPE).token
    response = requests.post(
        f"{endpoint}/contentsafety/text:shieldPrompt",
        params={"api-version": PROMPT_SHIELDS_API_VERSION},
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
        json={"userPrompt": text, "documents": [text]},  # also screen as a document
        timeout=10,
    )
    response.raise_for_status()
    result = response.json()
    user_attack = bool(result["userPromptAnalysis"]["attackDetected"])
    document_attack = any(doc["attackDetected"] for doc in result.get("documentsAnalysis", []))
    return user_attack or document_attack


def analyze_harm(safety: ContentSafetyClient, text: str) -> dict:
    """Return {category: severity} for hate, sexual, violence and self-harm."""
    result = safety.analyze_text(AnalyzeTextOptions(text=text))
    return {
        str(getattr(item.category, "value", item.category)): int(item.severity or 0)
        for item in result.categories_analysis
    }


def _json(status: int, body: dict) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(body), status_code=status, mimetype="application/json")


@app.route(route="screen", methods=["POST"])
def screen(req: func.HttpRequest) -> func.HttpResponse:
    try:
        body = req.get_json()
    except ValueError:
        return _json(400, {"error": "Request body must be JSON."})

    text = str(body.get("message", "")).strip() if isinstance(body, dict) else ""
    if not text:
        return _json(400, {"error": "Field 'message' is required."})
    if len(text) > MAX_CHARS:
        return _json(413, {"error": f"Message must be {MAX_CHARS} characters or fewer."})

    credential, safety, container = _clients()
    try:
        attack = shield_prompt(credential, text)
        categories = analyze_harm(safety, text)
    except Exception:  # fail closed: if screening is unavailable, nothing gets through
        logging.exception("Content Safety call failed")
        return _json(503, {"decision": "error", "error": "Screening unavailable, try again later."})

    harmful = [name for name, severity in categories.items() if severity >= SEVERITY_THRESHOLD]
    decision = "blocked" if attack or harmful else "allowed"

    record = {
        "id": str(uuid.uuid4()),
        "receivedAt": datetime.now(timezone.utc).isoformat(),
        "decision": decision,
        "promptAttack": attack,
        "categories": categories,
        "length": len(text),
    }
    if decision == "allowed":
        record["message"] = text  # blocked text is never stored (data minimisation)
    container.create_item(record)

    # Log the decision only, never the message content.
    logging.info("decision=%s promptAttack=%s harmful=%s", decision, attack, harmful)
    return _json(200, {"id": record["id"], "decision": decision, "promptAttack": attack,
                       "categories": categories, "blockedFor": harmful})
