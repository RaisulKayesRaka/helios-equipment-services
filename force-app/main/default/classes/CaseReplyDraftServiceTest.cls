@IsTest
private class CaseReplyDraftServiceTest {

    private class StubGenerator implements CaseReplyDraftService.ReplyGenerator {
        public String lastCoverage;
        public Id lastCaseId;
        public Id lastEquipmentId;
        public String generate(Id caseId, Id equipmentId, String coveragePosition) {
            lastCaseId = caseId;
            lastEquipmentId = equipmentId;
            lastCoverage = coveragePosition;
            return 'Dear customer, draft';
        }
    }

    @TestSetup
    static void setup() {
        Account acc = new Account(Name = 'Test Account');
        insert acc;
        Product2 prod = new Product2(Name = 'Chiller X', IsActive = true);
        insert prod;

        Equipment__c uncovered = new Equipment__c(
            Account__c = acc.Id, Product__c = prod.Id, Serial_Number__c = 'SN-T-1');
        Equipment__c covered = new Equipment__c(
            Account__c = acc.Id, Product__c = prod.Id, Serial_Number__c = 'SN-T-2');
        insert new List<Equipment__c>{ uncovered, covered };

        Coverage_Plan__c plan = new Coverage_Plan__c(
            Name = 'Active Plan', Account__c = acc.Id, Status__c = 'Active',
            Service_Level__c = 'Premium',
            Start_Date__c = Date.today().addDays(-30),
            End_Date__c = Date.today().addDays(300));
        insert plan;
        insert new Equipment_Coverage__c(Coverage_Plan__c = plan.Id, Equipment__c = covered.Id);
        covered.Current_Coverage_Plan__c = plan.Id;
        update covered;

        insert new List<Case>{
            new Case(AccountId = acc.Id, Subject = 'Uncovered case',
                     Equipment__c = uncovered.Id, Origin = 'Email'),
            new Case(AccountId = acc.Id, Subject = 'Covered case',
                     Equipment__c = covered.Id, Origin = 'Email'),
            new Case(AccountId = acc.Id, Subject = 'No equipment case', Origin = 'Web')
        };
    }

    // ---------- draftReply ----------

    @IsTest
    static void passesNotCoveredWhenUnitHasNoPlan() {
        StubGenerator stub = new StubGenerator();
        CaseReplyDraftService.generator = stub;
        Case c = [SELECT Id, Equipment__c FROM Case WHERE Subject = 'Uncovered case'];

        Test.startTest();
        String result = CaseReplyDraftService.draftReply(c.Id);
        Test.stopTest();

        System.assertEquals('Dear customer, draft', result);
        System.assertEquals('Not Covered', stub.lastCoverage);
        System.assertEquals(c.Id, stub.lastCaseId);
        System.assertEquals(c.Equipment__c, stub.lastEquipmentId);
    }

    @IsTest
    static void passesCoveredWhenUnitHasActivePlan() {
        StubGenerator stub = new StubGenerator();
        CaseReplyDraftService.generator = stub;
        Case c = [SELECT Id FROM Case WHERE Subject = 'Covered case'];

        CaseReplyDraftService.draftReply(c.Id);

        System.assertEquals('Covered', stub.lastCoverage,
            'The live formula result must be passed to the template');
    }

    @IsTest
    static void blocksCaseWithoutEquipment() {
        CaseReplyDraftService.generator = new StubGenerator();
        Case c = [SELECT Id FROM Case WHERE Subject = 'No equipment case'];
        try {
            CaseReplyDraftService.draftReply(c.Id);
            System.assert(false, 'Expected ReplyDraftException');
        } catch (CaseReplyDraftService.ReplyDraftException e) {
            System.assertEquals(Label.AI_Reply_No_Equipment, e.getMessage());
        }
    }

    @IsTest
    static void blocksCaseThatNoLongerExists() {
        CaseReplyDraftService.generator = new StubGenerator();
        Case c = [SELECT Id FROM Case WHERE Subject = 'No equipment case'];
        Id deletedId = c.Id;
        delete c;
        try {
            CaseReplyDraftService.draftReply(deletedId);
            System.assert(false, 'Expected ReplyDraftException');
        } catch (CaseReplyDraftService.ReplyDraftException e) {
            System.assertEquals(Label.AI_Reply_Case_Not_Found, e.getMessage());
        }
    }

    // ---------- buildRequest ----------

    @IsTest
    static void buildRequestWrapsAllThreeInputs() {
        Case c = [SELECT Id, Equipment__c FROM Case WHERE Subject = 'Covered case'];

        ConnectApi.EinsteinPromptTemplateGenerationsInput request =
            CaseReplyDraftService.buildRequest(c.Id, c.Equipment__c, 'Expired');

        System.assertEquals(false, request.isPreview);
        System.assertEquals(3, request.inputParams.size());
        Map<String, String> caseValue =
            (Map<String, String>) request.inputParams.get('Input:Case').value;
        Map<String, String> equipmentValue =
            (Map<String, String>) request.inputParams.get('Input:Equipment').value;
        System.assertEquals(String.valueOf(c.Id), caseValue.get('id'));
        System.assertEquals(String.valueOf(c.Equipment__c), equipmentValue.get('id'));
        System.assertEquals('Expired', request.inputParams.get('Input:CoveragePosition').value);
        System.assertNotEquals(null, request.additionalConfig.applicationName);
    }

    // ---------- extractText / toTexts ----------

    @IsTest
    static void extractTextReturnsFirstGeneration() {
        String result = CaseReplyDraftService.extractText(
            new List<String>{ 'Hello from the model', 'Second option' });
        System.assertEquals('Hello from the model', result);
    }

    @IsTest
    static void extractTextRejectsNullList() {
        try {
            CaseReplyDraftService.extractText(null);
            System.assert(false, 'Expected ReplyDraftException');
        } catch (CaseReplyDraftService.ReplyDraftException e) {
            System.assertEquals(Label.AI_Reply_Unavailable, e.getMessage());
        }
    }

    @IsTest
    static void extractTextRejectsEmptyList() {
        try {
            CaseReplyDraftService.extractText(new List<String>());
            System.assert(false, 'Expected ReplyDraftException');
        } catch (CaseReplyDraftService.ReplyDraftException e) {
            System.assertEquals(Label.AI_Reply_Unavailable, e.getMessage());
        }
    }

    @IsTest
    static void extractTextRejectsBlankText() {
        try {
            CaseReplyDraftService.extractText(new List<String>{ '   ' });
            System.assert(false, 'Expected ReplyDraftException');
        } catch (CaseReplyDraftService.ReplyDraftException e) {
            System.assertEquals(Label.AI_Reply_Unavailable, e.getMessage());
        }
    }

    @IsTest
    static void toTextsReturnsEmptyListForNullResponse() {
        System.assert(CaseReplyDraftService.toTexts(null).isEmpty());
    }

    // ---------- real generator (platform call) ----------

    @IsTest
    static void realGeneratorNeverLeaksARawException() {
        Case c = [SELECT Id, Equipment__c FROM Case WHERE Subject = 'Covered case'];
        CaseReplyDraftService.PromptTemplateReplyGenerator realGenerator =
            new CaseReplyDraftService.PromptTemplateReplyGenerator();
        try {
            String result = realGenerator.generate(c.Id, c.Equipment__c, 'Covered');
            System.assertNotEquals(null, result);
        } catch (CaseReplyDraftService.ReplyDraftException e) {
            // Tests cannot reach a real LLM, so the friendly error is the expected outcome
            System.assertEquals(Label.AI_Reply_Unavailable, e.getMessage());
        }
    }
}