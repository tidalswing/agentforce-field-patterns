/**
 * Agent action: can this product be ordered, and at what price?
 *
 * Design rules for agent-facing actions:
 *  - Never throw to the agent. Every outcome is a reasonCode the topic
 *    instructions can branch on, plus a message written as guidance for the agent.
 *  - Bulk-safe: two or three queries total, regardless of how many requests arrive.
 *  - Runs as the agent user: `with sharing` plus WITH USER_MODE, so object and
 *    field permissions are enforced instead of silently widened.
 */
public with sharing class ProductAvailabilityAction {

    public static final String OK = 'OK';
    public static final String INVALID_INPUT = 'INVALID_INPUT';
    public static final String NOT_FOUND = 'NOT_FOUND';
    public static final String AMBIGUOUS_PRODUCT = 'AMBIGUOUS_PRODUCT';
    public static final String NO_PRICE = 'NO_PRICE';
    public static final String OUT_OF_STOCK = 'OUT_OF_STOCK';
    public static final String INSUFFICIENT_STOCK = 'INSUFFICIENT_STOCK';
    public static final String ACCESS_DENIED = 'ACCESS_DENIED';

    public class Request {
        @InvocableVariable(required=true label='Product Code' description='The product code (SKU) the customer asked about.')
        public String productCode;

        @InvocableVariable(label='Quantity' description='Units the customer wants. Defaults to 1.')
        public Integer quantity;

        @InvocableVariable(label='Price Book Id' description='Optional. Defaults to the standard price book.')
        public Id pricebookId;
    }

    public class Result {
        @InvocableVariable(label='Can Order' description='True only when the product is active, priced, and in stock for the requested quantity.')
        public Boolean canOrder = false;

        @InvocableVariable(label='Reason Code' description='OK, INVALID_INPUT, NOT_FOUND, AMBIGUOUS_PRODUCT, NO_PRICE, OUT_OF_STOCK, INSUFFICIENT_STOCK, or ACCESS_DENIED.')
        public String reasonCode;

        @InvocableVariable(label='Message' description='What happened and what the agent should do next.')
        public String message;

        @InvocableVariable(label='Product Id' description='Set when exactly one active product matched.')
        public Id productId;

        @InvocableVariable(label='Product Name' description='Display name of the matched product.')
        public String productName;

        @InvocableVariable(label='Price Book Entry Id' description='The entry the price came from.')
        public Id pricebookEntryId;

        @InvocableVariable(label='Price Book Id' description='The price book the price came from.')
        public Id pricebookId;

        @InvocableVariable(label='Unit Price' description='Price from the price book. Quote only this value.')
        public Decimal unitPrice;

        @InvocableVariable(label='Quantity Available' description='Units on hand, when known.')
        public Decimal quantityAvailable;
    }

    @InvocableMethod(
        label='Check Product Availability'
        description='Looks up a product by code and reports price, stock, and whether it can be ordered. Call this before quoting a price or offering to place an order.'
        category='Agent Actions'
    )
    public static List<Result> check(List<Request> requests) {
        return evaluate(requests);
    }

    /** Shared by PlaceOrderAction so the order path re-checks with the same rules. */
    public static List<Result> evaluate(List<Request> requests) {
        Set<String> codes = new Set<String>();
        Boolean needsDefaultPricebook = false;
        for (Request r : requests) {
            if (r != null && String.isNotBlank(r.productCode)) {
                codes.add(r.productCode.trim());
                if (r.pricebookId == null) {
                    needsDefaultPricebook = true;
                }
            }
        }

        Map<String, List<Product2>> productsByCode = new Map<String, List<Product2>>();
        Map<String, PricebookEntry> entriesByKey = new Map<String, PricebookEntry>();
        Id defaultPricebookId;
        try {
            for (Product2 p : [
                SELECT Id, Name, ProductCode, Quantity_On_Hand__c
                FROM Product2
                WHERE ProductCode IN :codes AND IsActive = true
                WITH USER_MODE
            ]) {
                if (!productsByCode.containsKey(p.ProductCode)) {
                    productsByCode.put(p.ProductCode, new List<Product2>());
                }
                productsByCode.get(p.ProductCode).add(p);
            }

            if (needsDefaultPricebook) {
                defaultPricebookId = standardPricebookId();
            }
            Set<Id> pricebookIds = new Set<Id>{ defaultPricebookId };
            for (Request r : requests) {
                if (r != null && r.pricebookId != null) {
                    pricebookIds.add(r.pricebookId);
                }
            }

            Set<Id> productIds = new Set<Id>();
            for (List<Product2> sameCode : productsByCode.values()) {
                for (Product2 p : sameCode) {
                    productIds.add(p.Id);
                }
            }
            for (PricebookEntry e : [
                SELECT Id, Product2Id, Pricebook2Id, UnitPrice
                FROM PricebookEntry
                WHERE Product2Id IN :productIds AND Pricebook2Id IN :pricebookIds AND IsActive = true
                WITH USER_MODE
            ]) {
                entriesByKey.put(key(e.Product2Id, e.Pricebook2Id), e);
            }
        } catch (QueryException e) {
            // WITH USER_MODE throws when the running user lacks object or field access.
            // Report it as a reason code; the agent must not guess an answer instead.
            List<Result> denied = new List<Result>();
            for (Request r : requests) {
                denied.add(result(ACCESS_DENIED,
                    'This agent is not permitted to read product data. Do not quote prices or stock; transfer to a team member.'));
            }
            return denied;
        }

        List<Result> results = new List<Result>();
        for (Request r : requests) {
            results.add(evaluateOne(r, productsByCode, entriesByKey, defaultPricebookId));
        }
        return results;
    }

    private static Result evaluateOne(
        Request r,
        Map<String, List<Product2>> productsByCode,
        Map<String, PricebookEntry> entriesByKey,
        Id defaultPricebookId
    ) {
        if (r == null || String.isBlank(r.productCode)) {
            return result(INVALID_INPUT, 'A product code is required. Ask the customer which product they mean.');
        }
        Integer quantity = r.quantity == null ? 1 : r.quantity;
        if (quantity < 1) {
            return result(INVALID_INPUT, 'Quantity must be at least 1. Ask the customer how many they want.');
        }

        String code = r.productCode.trim();
        List<Product2> matches = productsByCode.get(code);
        if (matches == null) {
            return result(NOT_FOUND, 'No active product has code ' + code + '. Ask the customer to confirm the code; do not suggest a substitute on your own.');
        }
        if (matches.size() > 1) {
            return result(AMBIGUOUS_PRODUCT, 'More than one active product uses code ' + code + '. Do not choose one; transfer to a team member.');
        }

        Product2 product = matches[0];
        Result res = result(OK, null);
        res.productId = product.Id;
        res.productName = product.Name;
        res.quantityAvailable = product.Quantity_On_Hand__c;

        Id pricebookId = r.pricebookId != null ? r.pricebookId : defaultPricebookId;
        PricebookEntry entry = entriesByKey.get(key(product.Id, pricebookId));
        // A zero price is treated as missing: in practice it is a data gap, not a giveaway.
        if (entry == null || entry.UnitPrice == null || entry.UnitPrice <= 0) {
            return reason(res, NO_PRICE, product.Name + ' has no active price. Do not quote a price or place an order; offer a follow-up from the team.');
        }
        res.pricebookEntryId = entry.Id;
        res.pricebookId = entry.Pricebook2Id;
        res.unitPrice = entry.UnitPrice;

        // Blank stock means unknown, which is not the same as available.
        Decimal onHand = product.Quantity_On_Hand__c;
        if (onHand == null || onHand <= 0) {
            return reason(res, OUT_OF_STOCK, product.Name + ' is out of stock. Do not place an order; offer to notify the customer when it is back.');
        }
        if (onHand < quantity) {
            return reason(res, INSUFFICIENT_STOCK, 'Only ' + onHand.format() + ' of ' + product.Name + ' in stock. Ask whether the customer wants that many instead.');
        }

        res.canOrder = true;
        res.message = product.Name + ' is available at ' + entry.UnitPrice.format() + ' each.';
        return res;
    }

    private static Id standardPricebookId() {
        if (Test.isRunningTest()) {
            return Test.getStandardPricebookId();
        }
        List<Pricebook2> books = [SELECT Id FROM Pricebook2 WHERE IsStandard = true WITH USER_MODE LIMIT 1];
        return books.isEmpty() ? null : books[0].Id;
    }

    private static String key(Id productId, Id pricebookId) {
        return productId + '|' + pricebookId;
    }

    private static Result result(String reasonCode, String message) {
        Result res = new Result();
        res.reasonCode = reasonCode;
        res.message = message;
        return res;
    }

    private static Result reason(Result res, String reasonCode, String message) {
        res.reasonCode = reasonCode;
        res.message = message;
        res.canOrder = false;
        return res;
    }
}
