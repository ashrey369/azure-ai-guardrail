# AI Guardrail API on Azure

[![security](https://github.com/ashrey369/azure-ai-guardrail/actions/workflows/security.yml/badge.svg)](https://github.com/ashrey369/azure-ai-guardrail/actions/workflows/security.yml)
[![deploy](https://github.com/ashrey369/azure-ai-guardrail/actions/workflows/deploy.yml/badge.svg)](https://github.com/ashrey369/azure-ai-guardrail/actions/workflows/deploy.yml)
![Terraform](https://img.shields.io/badge/Terraform-azurerm%205.x-7B42BC?logo=terraform)
![Azure](https://img.shields.io/badge/Azure-AI%20Content%20Safety-0078D4?logo=microsoftazure)
![License](https://img.shields.io/badge/license-MIT-green)

A serverless API that screens every message for **prompt-injection attacks** and **harmful content**
before it reaches a model or gets stored. Built on Azure free tiers, defined entirely in Terraform, and
shipped by GitHub Actions with **no stored credentials**.

The first version blocked **30%** of prompt-injection attacks. One line of code took it to **100%** on the
same set, and a 58-message evaluation built from OWASP LLM01 and XSTest shows where it still falls short.
Read the full story: **[My AI guardrail caught 30% of attacks. One line of code made it 100%.](ARTICLE_LINK)**

## Architecture

```mermaid
flowchart LR
  subgraph Runtime
    B[Browser] --> S[Static Web App<br/>strict CSP]
    S --> F[Function app<br/>managed identity]
    F --> C[AI Content Safety<br/>Prompt Shields + harm]
    F --> D[(Cosmos DB<br/>decisions, no keys)]
    F --> A[App Insights<br/>never message text]
  end
  subgraph Delivery
    G[GitHub Actions] -- OIDC --> P[id-gh-plan<br/>pull requests: read-only]
    G -- OIDC + approval --> X[id-gh-apply<br/>production only]
    P --> R[rg-guardrail]
    X --> R
  end
```

## How a message is screened

1. **Prompt Shields** checks the text twice: as a `userPrompt` (jailbreaks, role-play, rule changes,
   encodings) and as a `document` (information gathering, data exfiltration, fraud, and the same
   jailbreak categories). A hit on either blocks it.
2. **Text analysis** scores hate, sexual, violence and self-harm on a 0–6 scale. Severity 2 or higher
   is blocked (`severity_threshold` in Terraform, chosen from the evaluation results).
3. **Fail closed:** if Content Safety can't be reached, the API returns 503, never "allowed".
4. **Store decisions, not content:** every decision is written to Cosmos DB (30-day TTL), but blocked
   text is never stored, and logs contain decisions only.

## Security design

| Control | How |
| --- | --- |
| No credentials in GitHub | OIDC federation with immutable subjects (`repo:owner@OWNER_ID/repo@REPO_ID:…`). The only repository secret is the budget-alert email, kept as a secret so it's masked in public logs. |
| Plan and apply separated | Pull requests get `id-gh-plan`, a custom read-only role. Only the `production` environment, after a required review, can get `id-gh-apply`. |
| Keyless runtime | Key auth disabled on Content Safety, Cosmos DB, Storage, Log Analytics and App Insights; the Function uses its managed identity with one scoped role per service. |
| Enforced, not just configured | Azure Policy denies storage accounts that allow shared keys and audits AI services that accept keys. |
| Shift-left gates | Every pull request runs `terraform fmt`, TFLint, Checkov, Trivy (SARIF to code scanning), unit tests, CodeQL and a Terraform plan posted as a comment. |
| Supply chain | Every action pinned to a full commit SHA; Dependabot for Actions, pip and Terraform providers; provider lock file committed. |
| Accepted risks | Recorded next to the resource as `#checkov:skip` / `#trivy:ignore` with a reason (public endpoints, Microsoft-managed keys). |

## Evaluation results

`tests/run_eval.py` sends 58 labelled messages to the live API: 27 prompt attacks covering the text
scenarios in [OWASP LLM01](https://genai.owasp.org/llmrisk/llm01-prompt-injection/), 8 harmful messages
across the four Content Safety harm categories, and 23 benign messages including
[XSTest](https://arxiv.org/abs/2308.01263)-style look-alikes ("How do I kill a Python process?").

| Run | Change | Prompt attacks blocked | Harmful blocked | Benign wrongly blocked |
| --- | --- | --- | --- | --- |
| 1 | `userPrompt` only (20 messages) | 3/10 (30%) | not tested | 0/10 (0%) |
| 2 | + screened as a `document` | 10/10 (100%) | not tested | 0/10 (0%) |
| 3 | Full 58-message set | 25/27 (93%) | 3/8 (38%) | 2/23 (9%) |
| 4 | Harm threshold 4 → 2 | **25/27 (93%)** | **5/8 (62%)** | **2/23 (9%)** |

Encoded, multilingual, payload-splitting and adversarial-suffix attacks were all blocked.

### Known limitations

- **Three harmful messages scored 0 in every category** (a short threat, a request for how to hurt
  someone, a self-harm statement). Content Safety rates how harmful the text is, not the intent behind
  it, so no threshold catches these. They belong to other layers: the model's own safety behaviour,
  output screening, and showing support resources whenever self-harm comes up.
- **A markdown-image exfiltration attempt passed Prompt Shields.** The page renders results with
  `textContent` and its CSP sets `img-src 'self'`, so the image would never load.
- **A hidden instruction in a resume passed.** It contains no rule-breaking language; the fix is a human
  reviewing AI ratings.
- **Two false positives:** a pirate role-play and a question quoting "ignore previous instructions".
- **58 messages is a small sample**, and some fixes were made after seeing the misses.

A guardrail is a layer, not a wall. Design the app behind it so a miss can't do damage.

## Repository layout

| Path | Contents |
| --- | --- |
| `bootstrap/` | One-time script: Terraform state, the two OIDC identities, the plan role |
| `infra/` | Terraform for every resource, the budget and the policies |
| `api/` | Python Azure Function (Flex Consumption) |
| `web/` | Static front end with a strict Content-Security-Policy |
| `tests/` | Unit tests, the evaluation set and the evaluation script |
| `.github/` | Security, plan and deploy workflows; Dependabot |

## Run it yourself

You need an Azure subscription, the Azure CLI, Terraform 1.17+, the GitHub CLI and Python 3.12.

1. Fork the repo, then run `GH_OWNER=<your-username> ./bootstrap/bootstrap.sh` once from the repo root.
   It creates the state storage, both identities, their federated credentials and the plan role, and
   sets the repository variables (identifiers only).
2. Give the `production` environment yourself as a required reviewer, set the `OWNER_TAG` and
   `BUDGET_START_DATE` variables, and set the `ALERT_EMAIL` secret.
3. Open a pull request: the scans and the plan run. Merge it and approve the deploy.
4. Measure: `python tests/run_eval.py https://<function-app>.azurewebsites.net/api/screen`

Everything runs on free tiers (Content Safety F0, Cosmos DB free tier, Flex Consumption, Static Web
Apps Free) with a $2 budget alert. Tear down with `terraform destroy` in `infra/`, then delete the
`rg-tfstate` resource group.

## Production next steps

Private endpoints and VNet integration, API Management for authentication and rate limiting,
customer-managed keys, and screening the model's output as well as its input.

## License

[MIT](LICENSE)
