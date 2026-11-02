@IsTest
private class HESAgentPermissionsTest {
    @TestSetup
    static void setup() {
        // Use the shared profile of the real engineer persona, without a profile-name dependency.
        Id baseProfile = [SELECT ProfileId FROM User WHERE Id IN
            (SELECT AssigneeId FROM PermissionSetAssignment
             WHERE PermissionSet.Name='HES_Field_Engineer') LIMIT 1].ProfileId;
        List<User> users = new List<User>();
        for (String alias : new List<String>{'agent8','base8'}) {
            users.add(new User(Alias=alias,LastName=alias,Email=alias+'@example.test',
                Username=alias+'.'+UserInfo.getOrganizationId()+'.'+Datetime.now().getTime()+'@example.test',
                ProfileId=baseProfile,TimeZoneSidKey='Europe/Brussels',LocaleSidKey='en_US',
                EmailEncodingKey='UTF-8',LanguageLocaleKey='en_US'));
        }
        insert users;
        insert new PermissionSetLicenseAssign(AssigneeId=users[0].Id,
            PermissionSetLicenseId=[SELECT Id FROM PermissionSetLicense
                WHERE DeveloperName='EinsteinGPTPromptTemplatesPsl'].Id);
        insert new PermissionSetAssignment(AssigneeId=users[0].Id,
            PermissionSetId=[SELECT Id FROM PermissionSet WHERE Name='HES_AGENT_USER'].Id);
        insert new GroupMember(UserOrGroupId=users[0].Id,
            GroupId=[SELECT Id FROM Group WHERE DeveloperName='Dispatchers_Benelux' AND Type='Regular'].Id);
        System.runAs(new User(Id=UserInfo.getUserId())) {
            Account account = new Account(Name='Agent permission customer',Region__c='Benelux');
            insert account;
            Coverage_Plan__c plan = new Coverage_Plan__c(Name='Agent permission plan',Account__c=account.Id,
                Status__c='Active',Service_Level__c='Standard',Start_Date__c=Date.today().addDays(-1),
                End_Date__c=Date.today().addDays(30));
            insert plan;
            insert new Equipment__c(Account__c=account.Id,Serial_Number__c='AGENT-PERM-UNIT',
                Status__c='Installed',Current_Coverage_Plan__c=plan.Id);
            insert new Case(AccountId=account.Id,Subject='Agent private case',Origin='Phone');
        }
    }

    private static User actor(String alias) {
        return [SELECT Id FROM User WHERE Alias=:alias LIMIT 1];
    }

    @IsTest
    static void sharedProfileHasNoBusinessAccess() {
        System.runAs(actor('base8')) {
            for (String name : new List<String>{'Account','Contact','Case','Opportunity','Equipment__c',
                    'Coverage_Plan__c','Capacity__c','ServiceContract','Entitlement'}) {
                Assert.isFalse(Schema.getGlobalDescribe().get(name).getDescribe().isAccessible(), name);
            }
            Assert.isFalse(Equipment__c.Serial_Number__c.getDescribe().isAccessible());
            Assert.isFalse(Case.Invoice_Reference__c.getDescribe().isAccessible());
        }
    }

    @IsTest
    static void agentReadsCoverageAndCreatesWithoutElevation() {
        Account account=[SELECT Id FROM Account WHERE Name='Agent permission customer'];
        Equipment__c equipment=[SELECT Id FROM Equipment__c WHERE Serial_Number__c='AGENT-PERM-UNIT'];
        System.runAs(actor('agent8')) {
            Assert.isTrue(Knowledge__kav.Article_Body__c.getDescribe().isAccessible());
            Assert.isFalse(Knowledge__kav.SObjectType.getDescribe().isCreateable());
            Assert.isFalse(Case.SObjectType.getDescribe().getRecordTypeInfosByDeveloperName()
                .get('Billing').isAvailable(),'The agent creates Technical cases, not Billing cases.');
            Test.startTest();
            EquipmentCoverageAction.Request request=new EquipmentCoverageAction.Request();
            request.serialNumber='AGENT-PERM-UNIT';
            EquipmentCoverageAction.Result coverage=EquipmentCoverageAction.getCoverage(
                new List<EquipmentCoverageAction.Request>{request})[0];
            Assert.isTrue(coverage.coverageAvailable);
            Assert.areEqual('Covered',coverage.coveragePosition);
            Assert.areEqual(Date.today().addDays(30),coverage.coverageEndDate);
            Flow.Interview.Create_Service_Case flow=new Flow.Interview.Create_Service_Case(
                new Map<String,Object>{'accountId'=>String.valueOf(account.Id),
                    'equipmentId'=>String.valueOf(equipment.Id),'caseSubject'=>'Agent permission created case',
                    'caseDescription'=>'A service visit is requested.'});
            flow.start();
            Assert.areEqual(true,flow.getVariableValue('caseCreated'));
            List<Case> visible=[SELECT Id,CaseNumber,Subject,Status,Priority,Region__c,OwnerId
                FROM Case WHERE Subject='Agent permission created case' WITH USER_MODE];
            Assert.areEqual(1,visible.size());
            Assert.areEqual(visible[0].CaseNumber,flow.getVariableValue('caseNumber'));
            Assert.areEqual('New',visible[0].Status);
            Assert.areEqual('Medium',visible[0].Priority);
            Boolean denied=false;
            try {
                Database.update(new Case(Id=visible[0].Id,Subject='Unauthorized update'),AccessLevel.USER_MODE);
            } catch (Exception expected) {
                Assert.isTrue(expected instanceof DmlException || expected instanceof TypeException);
                denied=true;
            }
            Assert.isTrue(denied,'Case Create must not allow updating an existing case.');
            denied=false;
            try { Database.delete(new Case(Id=visible[0].Id),AccessLevel.USER_MODE); }
            catch (Exception expected) {
                Assert.isTrue(expected instanceof DmlException || expected instanceof TypeException);
                denied=true;
            }
            Assert.isTrue(denied,'Case Create must not allow deleting an existing case.');
            Assert.isFalse(FeatureManagement.checkPermission('Bypass_Validation_Rules'));
            Assert.isFalse(FeatureManagement.checkPermission('Reassign_Cases'));
            Test.stopTest();
        }
    }

    @IsTest
    static void agentCannotReadFinancialsExtraFieldsOrPrivateCases() {
        System.runAs(actor('agent8')) {
            Assert.isFalse(Opportunity.SObjectType.getDescribe().isAccessible());
            Assert.isFalse(Opportunity.Margin_Percent__c.getDescribe().isAccessible());
            Assert.isFalse(Opportunity.Estimated_Cost__c.getDescribe().isAccessible());
            Assert.isFalse(Contact.SObjectType.getDescribe().isAccessible());
            Assert.isFalse(Case.Invoice_Reference__c.getDescribe().isAccessible());
            Assert.isFalse(Equipment__c.Site_Address__c.getDescribe().isAccessible());
            Assert.isFalse(Case.SObjectType.getDescribe().isUpdateable());
            Assert.isFalse(Case.SObjectType.getDescribe().isDeletable());
            Assert.isFalse(Equipment__c.SObjectType.getDescribe().isUpdateable());
            Test.startTest();
            Boolean denied=false;
            try { Database.query('SELECT Margin_Percent__c FROM Opportunity WITH USER_MODE'); }
            catch (QueryException expected) { denied=true; }
            Assert.isTrue(denied,'Financial query must fail under the agent permissions.');
            denied=false;
            try { Database.query('SELECT Invoice_Reference__c FROM Case WITH USER_MODE'); }
            catch (QueryException expected) { denied=true; }
            Assert.isTrue(denied,'Unnecessary Case field query must fail.');
            Assert.areEqual(0,[SELECT COUNT() FROM Case WHERE Subject='Agent private case' WITH USER_MODE]);
            Test.stopTest();
        }
    }
}
