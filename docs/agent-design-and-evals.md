# Topic design and evaluation notes

Notes from building customer-facing Agentforce agents (ordering, scheduling,
intake). The Apex actions in `force-app/` follow these rules.

## Topics

- **One job per topic.** "Product questions and orders" is one topic. "General
  help" is not a topic; it is where misroutes go to hide. If a topic's
  classification description needs the word "or" more than once, split it.
- **The classification description says when *not* to use the topic.** Example:
  "Use when the customer asks about price, stock, or placing an order for a
  product. Do not use for returns or order status." Most misrouting comes from
  overlap, and exclusions fix overlap faster than more examples.
- **Keep the action list short.** Three to five actions per topic. Every extra
  action is another way for the planner to pick the wrong one.

## Instructions

- **Branch on reason codes, not on prose.** The actions return `reasonCode`
  values, so instructions can be exact:
  - "If Check Product Availability returns NO_PRICE or OUT_OF_STOCK, do not
    quote a price and do not call Place Draft Order."
  - "Quote only the Unit Price returned by the action. Never estimate a price."
  - "Before Place Draft Order, read back product, quantity, and unit price, and
    get a clear yes."
- **Put hard rules in code, and say them in instructions too.** The instruction
  keeps the conversation sensible; the Apex guard is what holds when the model
  ignores the instruction. `PlaceOrderAction` re-checks price and stock itself
  and takes the price from the price book, not from the agent.
- **Write action messages to the agent.** `message` says what happened and what
  to do next ("Do not place an order; offer to notify the customer"). That works
  better than a customer-ready sentence the agent may paraphrase badly.
- **Name the escalation path.** Each refusal message ends with a next step. An
  agent with no next step tends to invent one.

## Permissions

The agent runs as a dedicated agent user. Give it a permission set with exactly
the objects, fields, and Apex classes its actions need (see
`Agent_Product_Actions`). Actions use `with sharing` and `WITH USER_MODE`, so a
missing permission shows up as `ACCESS_DENIED` in testing instead of as data the
agent should never have seen.

## Evaluation loop

How failed conversations become regression tests:

1. **Collect.** Review a sample of conversations each week, plus every one that
   escalated, ended in a refusal, or got a negative rating. Session traces show
   the topic chosen, each action call, its inputs, and its outputs.
2. **Classify the failure.** Most fall into a few buckets:
   - wrong topic (classification description overlap)
   - right topic, wrong action, or an action skipped
   - right action, bad inputs (for example a product name passed as a code)
   - action correct, response wrong (a price or count the action never returned)
   - policy miss (ordered without confirmation)
3. **Fix at the lowest layer that holds.** Data or permission fixes first, then
   action code (return a clearer reason code), then instructions, then topic
   descriptions. A rule that matters for money or data goes in code.
4. **Add a test case before closing.** Each reviewed failure becomes one case in
   the agent's test suite (utterance, expected topic, expected action, and an
   expected-response check). If the fix was in Apex, it also gets an Apex test,
   like the refusal tests in `AgentProductActionsTest`.
5. **Run the suite on every change.** Instruction edits are code changes. Run
   the agent test suite before activating a new version, and compare pass rates
   against the previous version, not against a fixed bar.

Response checks pair well with the grounding checker in `agent-safety/`: any
figure in a reply that does not appear in the action outputs for that turn is
flagged, which catches invented prices without needing a judge model.
