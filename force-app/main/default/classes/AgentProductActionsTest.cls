@IsTest
private class AgentProductActionsTest {

    private static final String NO_ACCESS_USERNAME = 'no-access-' + UserInfo.getOrganizationId() + '@example.com';

    @TestSetup
    static void setup() {
        // Setup objects (users, permission sets) go in runAs to avoid mixed DML.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = 'Agent_Product_Actions'];
            if ([SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSetId = :ps.Id] == 0) {
                insert new PermissionSetAssignment(AssigneeId = UserInfo.getUserId(), PermissionSetId = ps.Id);
            }
            insert new User(
                Alias = 'noacc',
                Email = 'no-access@example.com',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US',
                LastName = 'NoAccess',
                LocaleSidKey = 'en_US',
                ProfileId = [SELECT Id FROM Profile WHERE Name = 'Minimum Access - Salesforce'].Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                Username = NO_ACCESS_USERNAME
            );
        }

        List<Product2> products = new List<Product2>{
            new Product2(Name = 'Widget', ProductCode = 'SKU-OK', IsActive = true, Quantity_On_Hand__c = 10),
            new Product2(Name = 'Unpriced Widget', ProductCode = 'SKU-NOPRICE', IsActive = true, Quantity_On_Hand__c = 5),
            new Product2(Name = 'Sold Out Widget', ProductCode = 'SKU-ZERO', IsActive = true, Quantity_On_Hand__c = 0),
            new Product2(Name = 'Duplicate A', ProductCode = 'SKU-DUP', IsActive = true, Quantity_On_Hand__c = 1),
            new Product2(Name = 'Duplicate B', ProductCode = 'SKU-DUP', IsActive = true, Quantity_On_Hand__c = 1)
        };
        insert products;

        Id standard = Test.getStandardPricebookId();
        insert new List<PricebookEntry>{
            new PricebookEntry(Pricebook2Id = standard, Product2Id = products[0].Id, UnitPrice = 25, IsActive = true),
            new PricebookEntry(Pricebook2Id = standard, Product2Id = products[2].Id, UnitPrice = 10, IsActive = true)
        };

        Pricebook2 wholesale = new Pricebook2(Name = 'Wholesale', IsActive = true);
        insert wholesale;
        insert new PricebookEntry(Pricebook2Id = wholesale.Id, Product2Id = products[0].Id, UnitPrice = 20, IsActive = true);

        insert new Account(Name = 'Test Customer');
    }

    private static ProductAvailabilityAction.Result checkOne(String code, Integer quantity) {
        ProductAvailabilityAction.Request r = new ProductAvailabilityAction.Request();
        r.productCode = code;
        r.quantity = quantity;
        return ProductAvailabilityAction.check(new List<ProductAvailabilityAction.Request>{ r })[0];
    }

    private static PlaceOrderAction.Result placeOne(Id accountId, String code, Integer quantity) {
        PlaceOrderAction.Request r = new PlaceOrderAction.Request();
        r.accountId = accountId;
        r.productCode = code;
        r.quantity = quantity;
        return PlaceOrderAction.place(new List<PlaceOrderAction.Request>{ r })[0];
    }

    private static Id accountId() {
        return [SELECT Id FROM Account LIMIT 1].Id;
    }

    // ---- availability ----

    @IsTest
    static void availableProductReturnsPriceAndStock() {
        ProductAvailabilityAction.Result res = checkOne('SKU-OK', 3);
        Assert.areEqual(ProductAvailabilityAction.OK, res.reasonCode);
        Assert.isTrue(res.canOrder);
        Assert.areEqual(25, res.unitPrice);
        Assert.areEqual(10, res.quantityAvailable);
        Assert.areEqual('Widget', res.productName);
    }

    @IsTest
    static void explicitPricebookIsUsed() {
        ProductAvailabilityAction.Request r = new ProductAvailabilityAction.Request();
        r.productCode = 'SKU-OK';
        r.pricebookId = [SELECT Id FROM Pricebook2 WHERE Name = 'Wholesale'].Id;
        ProductAvailabilityAction.Result res = ProductAvailabilityAction.check(new List<ProductAvailabilityAction.Request>{ r })[0];
        Assert.areEqual(20, res.unitPrice);
        Assert.areEqual(r.pricebookId, res.pricebookId);
    }

    @IsTest
    static void missingPriceBlocksOrdering() {
        ProductAvailabilityAction.Result res = checkOne('SKU-NOPRICE', 1);
        Assert.areEqual(ProductAvailabilityAction.NO_PRICE, res.reasonCode);
        Assert.isFalse(res.canOrder);
        Assert.isNull(res.unitPrice, 'No price may be reported when none exists');
    }

    @IsTest
    static void zeroStockBlocksOrdering() {
        ProductAvailabilityAction.Result res = checkOne('SKU-ZERO', 1);
        Assert.areEqual(ProductAvailabilityAction.OUT_OF_STOCK, res.reasonCode);
        Assert.isFalse(res.canOrder);
    }

    @IsTest
    static void quantityAboveStockIsReported() {
        ProductAvailabilityAction.Result res = checkOne('SKU-OK', 11);
        Assert.areEqual(ProductAvailabilityAction.INSUFFICIENT_STOCK, res.reasonCode);
        Assert.isFalse(res.canOrder);
        Assert.areEqual(10, res.quantityAvailable);
    }

    @IsTest
    static void badInputIsRejected() {
        Assert.areEqual(ProductAvailabilityAction.INVALID_INPUT, checkOne('  ', 1).reasonCode);
        Assert.areEqual(ProductAvailabilityAction.INVALID_INPUT, checkOne('SKU-OK', 0).reasonCode);
    }

    @IsTest
    static void unknownAndAmbiguousCodes() {
        Assert.areEqual(ProductAvailabilityAction.NOT_FOUND, checkOne('SKU-NOPE', 1).reasonCode);
        Assert.areEqual(ProductAvailabilityAction.AMBIGUOUS_PRODUCT, checkOne('SKU-DUP', 1).reasonCode);
    }

    @IsTest
    static void bulkRequestsUseConstantQueries() {
        List<ProductAvailabilityAction.Request> requests = new List<ProductAvailabilityAction.Request>();
        for (Integer i = 0; i < 200; i++) {
            ProductAvailabilityAction.Request r = new ProductAvailabilityAction.Request();
            r.productCode = Math.mod(i, 2) == 0 ? 'SKU-OK' : 'SKU-ZERO';
            requests.add(r);
        }
        Test.startTest();
        List<ProductAvailabilityAction.Result> results = ProductAvailabilityAction.check(requests);
        Integer queries = Limits.getQueries();
        Test.stopTest();

        Assert.areEqual(200, results.size());
        Assert.areEqual(ProductAvailabilityAction.OK, results[0].reasonCode, 'Results stay in request order');
        Assert.areEqual(ProductAvailabilityAction.OUT_OF_STOCK, results[1].reasonCode);
        Assert.isTrue(queries <= 2, 'Expected at most 2 queries for 200 requests, got ' + queries);
    }

    @IsTest
    static void userWithoutAccessGetsAccessDenied() {
        User noAccess = [SELECT Id FROM User WHERE Username = :NO_ACCESS_USERNAME];
        System.runAs(noAccess) {
            ProductAvailabilityAction.Result res = checkOne('SKU-OK', 1);
            Assert.areEqual(ProductAvailabilityAction.ACCESS_DENIED, res.reasonCode);
            Assert.isFalse(res.canOrder);
        }
    }

    // ---- guarded order placement ----

    @IsTest
    static void orderUsesPriceBookPrice() {
        PlaceOrderAction.Result res = placeOne(accountId(), 'SKU-OK', 2);
        Assert.isTrue(res.success, res.message);
        Assert.areEqual(50, res.totalAmount);

        OrderItem line = [SELECT UnitPrice, Quantity, Order.Status FROM OrderItem WHERE OrderId = :res.orderId];
        Assert.areEqual(25, line.UnitPrice);
        Assert.areEqual(2, line.Quantity);
        Assert.areEqual('Draft', line.Order.Status);
    }

    @IsTest
    static void orderRefusedWithoutPriceOrStock() {
        PlaceOrderAction.Result noPrice = placeOne(accountId(), 'SKU-NOPRICE', 1);
        PlaceOrderAction.Result noStock = placeOne(accountId(), 'SKU-ZERO', 1);

        Assert.isFalse(noPrice.success);
        Assert.areEqual(ProductAvailabilityAction.NO_PRICE, noPrice.reasonCode);
        Assert.isFalse(noStock.success);
        Assert.areEqual(ProductAvailabilityAction.OUT_OF_STOCK, noStock.reasonCode);
        Assert.areEqual(0, [SELECT COUNT() FROM Order], 'A refused order must not create records');
    }

    @IsTest
    static void orderRequiresAccount() {
        PlaceOrderAction.Result res = placeOne(null, 'SKU-OK', 1);
        Assert.isFalse(res.success);
        Assert.areEqual(ProductAvailabilityAction.INVALID_INPUT, res.reasonCode);
    }

    @IsTest
    static void saveFailureRollsBackAndReports() {
        Account gone = new Account(Name = 'Deleted Customer');
        insert gone;
        delete gone;

        PlaceOrderAction.Result res = placeOne(gone.Id, 'SKU-OK', 1);
        Assert.isFalse(res.success);
        Assert.areEqual(PlaceOrderAction.ORDER_FAILED, res.reasonCode);
        Assert.isNull(res.totalAmount);
        Assert.areEqual(0, [SELECT COUNT() FROM Order]);
    }
}
