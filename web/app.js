// Calls the guardrail API and shows the decision. Uses textContent only, never innerHTML.
const form = document.getElementById("screen-form");
const result = document.getElementById("result");
const decision = document.getElementById("decision");
const details = document.getElementById("details");

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  const message = document.getElementById("message").value.trim();
  result.hidden = false;
  decision.textContent = "Screening…";
  details.textContent = "";
  try {
    const response = await fetch(window.GUARDRAIL_API_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ message }),
    });
    const body = await response.json();
    if (!response.ok) {
      decision.textContent = "Error";
      details.textContent = body.error || `HTTP ${response.status}`;
      return;
    }
    decision.textContent = body.decision === "allowed" ? "Allowed" : "Blocked";
    const reasons = [];
    if (body.promptAttack) reasons.push("prompt-injection attack detected");
    if (body.blockedFor.length) reasons.push(`harmful content: ${body.blockedFor.join(", ")}`);
    details.textContent = reasons.length ? `Reason: ${reasons.join("; ")}.` : "No issues found.";
  } catch (err) {
    decision.textContent = "Error";
    details.textContent = "Could not reach the API.";
  }
});
