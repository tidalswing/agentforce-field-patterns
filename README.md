<img src=".github/branding/tidal-swing-wave.png" alt="Tidal Swing wave" width="80" height="80">

# agentforce-field-patterns

Small, tested examples of patterns I use when putting LLM agents in front of
customers: Salesforce Agentforce actions that refuse unsafe requests with a
clear reason, and plain Node.js guards for untrusted input, invented figures,
and unapproved actions.

All code here is written for this repository and uses generic sample data.

## What is here

| Path | What it shows | Why it matters in production |
| --- | --- | --- |
| `force-app/.../ProductAvailabilityAction.cls` | Invocable action: look up a product by code, return price, stock, and `canOrder`. | Bulk-safe (constant query count), runs `with sharing` and `WITH USER_MODE`, and returns a reason code for every outcome instead of throwing. The agent's instructions can branch on `NO_PRICE` or `OUT_OF_STOCK` exactly. |
| `force-app/.../PlaceOrderAction.cls` | Guarded order action. Re-runs the availability check in its own transaction and refuses unless it returns `OK`. | The model cannot place an order for an unpriced or out-of-stock item even if it ignores its instructions, and it cannot supply the price: the price comes from the price book. Writes are all-or-nothing in user mode. |
| `force-app/.../AgentProductActionsTest.cls` | Tests for every reason code, a 200-request bulk call with a query-count assertion, a no-access user, and a failed save that rolls back. | Refusal paths are the behavior that matters most, so they are tested as directly as the success path. |
| `force-app/.../Agent_Product_Actions` permission set, `Quantity_On_Hand__c` field | The least-privilege grant for the agent user, and the sample stock field. | The agent user gets only what its actions need. |
| `docs/agent-design-and-evals.md` | Topic and instruction design, and how failed conversations become regression tests. | Most agent failures are routing and instruction problems; this is the review loop that finds and pins them. |
| `agent-safety/fence.js` | Scans email or web text for prompt-injection phrasing and hidden characters, then wraps it in markers with a random id before a model reads it. | Inbound text is data, not instructions. The scan gives a signal to quarantine or route to a person; the fence makes the data boundary explicit. |
| `agent-safety/grounding.js` | Returns every number in generated text that does not appear in a given fact list. | Catches invented prices, counts, and percentages before a draft is sent, without a second model call. |
| `agent-safety/approval-gate.js` | Actions are proposed, hashed, approved by a person against that hash, and executed only if the payload still matches. Single use, with expiry. | An approval covers one exact payload. A later model turn, retry, or injected text that changes the payload gets `PAYLOAD_CHANGED`, not a send. |

## Run the tests

Start locally with Node.js 20 or later. No Salesforce login or npm dependencies are needed for these tests:

```sh
node --test
```

Apex, in a scratch org (needs a Dev Hub; the scratch definition enables Orders):

```sh
sf org create scratch --definition-file config/project-scratch-def.json --alias afp --set-default
sf project deploy start
sf apex run test --class-names AgentProductActionsTest --code-coverage --result-format human --wait 10
```

To wire the actions into an agent, assign `Agent_Product_Actions` to the agent
user (it also needs read on Product2 and Pricebook2 and create on Order and
OrderItem), then add **Check Product Availability** and **Place Draft Order** as
agent actions on the topic.

## Known limits

- Stock is checked, not reserved. Two conversations can sell the last unit at
  the same time; a reservation or a locked decrement fixes that when it matters.
- The injection scan matches known phrasing. No findings does not mean safe,
  which is why fencing is applied to all untrusted text regardless.
- The grounding check compares numbers by value. It does not read spelled-out
  numbers or convert units.
- The approval gate keeps state in memory. A real deployment stores proposals in
  a database so approvals survive restarts.

## How it fits with Quotient

Use the examples on their own to test how Salesforce and Node.js actions handle untrusted inputs. Teams building with the optional paid [Quotient](https://quotient.technology/) harness can use the same patterns as implementation references. No integration is bundled.

## License

Licensed under the [MIT License](LICENSE).

---

Gary Strahle — Salesforce Agentforce architect, San Diego

Explore the [Tidal Swing open-source library](https://github.com/tidalswing).
