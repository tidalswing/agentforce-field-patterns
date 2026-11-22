/**
 * Agent action: place a draft order for one product line.
 *
 * Guardrail: the availability check runs again inside this transaction, and the
 * order is refused unless it returns OK. An earlier "in stock" answer from the
 * conversation is not trusted. The unit price always comes from the price book
 * entry; the agent cannot supply one, so a conversation cannot talk a price down.
 */
public with sharing class PlaceOrderAction {

    public static final String ORDER_FAILED = 'ORDER_FAILED';

    public class Request {
        @InvocableVariable(required=true label='Account Id' description='The customer account the order belongs to.')
        public Id accountId;

        @InvocableVariable(required=true label='Product Code' description='Product code confirmed with the customer.')
        public String productCode;

        @InvocableVariable(label='Quantity' description='Units confirmed with the customer. Defaults to 1.')
        public Integer quantity;

        @InvocableVariable(label='Price Book Id' description='Optional. Defaults to the standard price book.')
        public Id pricebookId;
    }

    public class Result {
        @InvocableVariable(label='Success' description='True when a draft order was created.')
        public Boolean success = false;

        @InvocableVariable(label='Reason Code' description='OK, ORDER_FAILED, or any reason code from Check Product Availability.')
        public String reasonCode;

        @InvocableVariable(label='Message' description='What happened and what the agent should do next.')
        public String message;

        @InvocableVariable(label='Order Id' description='The draft order, when created.')
        public Id orderId;

        @InvocableVariable(label='Total Amount' description='Unit price from the price book times quantity.')
        public Decimal totalAmount;
    }

    @InvocableMethod(
        label='Place Draft Order'
        description='Creates a draft order for one product. Refuses with a reason code when the product has no price or not enough stock. Confirm product and quantity with the customer before calling.'
        category='Agent Actions'
    )
    public static List<Result> place(List<Request> requests) {
        List<ProductAvailabilityAction.Request> checks = new List<ProductAvailabilityAction.Request>();
        for (Request r : requests) {
            ProductAvailabilityAction.Request c = new ProductAvailabilityAction.Request();
            c.productCode = r.productCode;
            c.quantity = r.quantity;
            c.pricebookId = r.pricebookId;
            checks.add(c);
        }
        List<ProductAvailabilityAction.Result> availability = ProductAvailabilityAction.evaluate(checks);

        List<Result> results = new List<Result>();
        List<Order> orders = new List<Order>();
        List<OrderItem> lines = new List<OrderItem>();
        List<Result> pending = new List<Result>();

        for (Integer i = 0; i < requests.size(); i++) {
            Request r = requests[i];
            ProductAvailabilityAction.Result avail = availability[i];
            Result res = new Result();
            res.reasonCode = avail.reasonCode;
            res.message = avail.message;
            results.add(res);

            if (r.accountId == null) {
                res.reasonCode = ProductAvailabilityAction.INVALID_INPUT;
                res.message = 'An account is required. Identify the customer before placing an order.';
                continue;
            }
            if (!avail.canOrder) {
                continue; // The guardrail: no price or no stock means no order.
            }

            Integer quantity = r.quantity == null ? 1 : r.quantity;
            orders.add(new Order(
                AccountId = r.accountId,
                Pricebook2Id = avail.pricebookId,
                EffectiveDate = Date.today(),
                Status = 'Draft'
            ));
            lines.add(new OrderItem(
                PricebookEntryId = avail.pricebookEntryId,
                Quantity = quantity,
                UnitPrice = avail.unitPrice
            ));
            res.totalAmount = avail.unitPrice * quantity;
            pending.add(res);
        }

        if (orders.isEmpty()) {
            return results;
        }

        Savepoint sp = Database.setSavepoint();
        try {
            Database.insert(orders, AccessLevel.USER_MODE);
            for (Integer i = 0; i < orders.size(); i++) {
                lines[i].OrderId = orders[i].Id;
            }
            Database.insert(lines, AccessLevel.USER_MODE);
        } catch (Exception e) {
            // Any failure here must come back as a reason code, not an unhandled
            // fault the agent improvises around. All-or-nothing keeps no half orders.
            Database.rollback(sp);
            for (Result res : pending) {
                res.reasonCode = ORDER_FAILED;
                res.message = 'The order could not be saved (' + e.getMessage().abbreviate(200) + '). Do not tell the customer it was placed; transfer to a team member.';
                res.totalAmount = null;
            }
            return results;
        }
        // ponytail: stock is checked, not reserved. Two agents selling the last unit at
        // once can both succeed; add a reservation or decrement under FOR UPDATE if that matters.

        for (Integer i = 0; i < pending.size(); i++) {
            pending[i].success = true;
            pending[i].reasonCode = ProductAvailabilityAction.OK;
            pending[i].orderId = orders[i].Id;
            pending[i].message = 'Draft order created. Read the total back to the customer and confirm.';
        }
        return results;
    }
}
