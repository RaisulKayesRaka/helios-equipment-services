@IsTest
private class EquipmentCoverageActionTest {
    @TestSetup
    static void setup() {
        List<PermissionSet> baselines = [
            SELECT ProfileId FROM PermissionSet
            WHERE IsOwnedByProfile = true
                AND Profile.UserLicense.Name = 'Salesforce'
                AND PermissionsModifyAllData = false AND PermissionsViewAllData = false
                AND Id NOT IN (SELECT ParentId FROM ObjectPermissions
                    WHERE SobjectType = 'Account' AND PermissionsRead = true)
            LIMIT 1
        ];
        Assert.areEqual(1, baselines.size(), 'A minimal Salesforce profile without Account Read is required.');
        PermissionSet flsBaseline = [
            SELECT Id, ProfileId FROM PermissionSet
            WHERE IsOwnedByProfile=true AND IsCustom=true
                AND Profile.UserLicense.Name='Salesforce'
                AND PermissionsModifyAllData=false AND PermissionsViewAllData=false
                AND Id IN (SELECT ParentId FROM FieldPermissions
                    WHERE Field='Equipment__c.Serial_Number__c' AND PermissionsRead=true)
            LIMIT 1
        ];
        // This setup-data change is isolated to the test transaction and rolled back.
        // All existing Salesforce profiles currently grant this field by default.
        FieldPermissions serialGrant = [
            SELECT Id, PermissionsRead, PermissionsEdit FROM FieldPermissions
            WHERE ParentId=:flsBaseline.Id AND Field='Equipment__c.Serial_Number__c'
        ];
        serialGrant.PermissionsEdit=false;
        serialGrant.PermissionsRead=false;
        update serialGrant;
        List<User> users = new List<User>();
        for (String alias : new List<String>{'a6allow', 'a6noacc', 'a6nofld'}) {
            users.add(new User(Alias=alias, LastName=alias,
                Email=alias+'@example.test',
                Username=alias+'.'+UserInfo.getOrganizationId()+'.'+Datetime.now().getTime()+'@example.test',
                ProfileId=alias=='a6nofld' ? flsBaseline.ProfileId : baselines[0].ProfileId, TimeZoneSidKey='Europe/Brussels',
                LocaleSidKey='en_US', EmailEncodingKey='UTF-8', LanguageLocaleKey='en_US'));
        }
        insert users;
        PermissionSet allowed = [SELECT Id FROM PermissionSet WHERE Name='HES_Coverage_Lookup'];
        PermissionSet noAccount = new PermissionSet(Name='Coverage_No_Account_Test', Label='Coverage No Account Test');
        PermissionSet noFields = new PermissionSet(Name='Coverage_No_Fields_Test', Label='Coverage No Fields Test');
        insert new List<PermissionSet>{noAccount, noFields};
        List<ObjectPermissions> objects = new List<ObjectPermissions>();
        for (String objectName : new List<String>{'Equipment__c', 'Coverage_Plan__c'}) {
            objects.add(new ObjectPermissions(ParentId=noAccount.Id, SobjectType=objectName, PermissionsRead=true));
            objects.add(new ObjectPermissions(ParentId=noFields.Id, SobjectType=objectName, PermissionsRead=true));
        }
        objects.add(new ObjectPermissions(ParentId=noFields.Id, SobjectType='Account', PermissionsRead=true));
        insert objects;
        insert new List<FieldPermissions>{
            new FieldPermissions(ParentId=noAccount.Id, SobjectType='Equipment__c',
                Field='Equipment__c.Serial_Number__c', PermissionsRead=true),
            new FieldPermissions(ParentId=noAccount.Id, SobjectType='Equipment__c',
                Field='Equipment__c.Current_Coverage_Plan__c', PermissionsRead=true)
        };
        insert new List<PermissionSetAssignment>{
            new PermissionSetAssignment(AssigneeId=users[0].Id, PermissionSetId=allowed.Id),
            new PermissionSetAssignment(AssigneeId=users[1].Id, PermissionSetId=noAccount.Id),
            new PermissionSetAssignment(AssigneeId=users[2].Id, PermissionSetId=noFields.Id)
        };

        System.runAs(new User(Id=UserInfo.getUserId())) {
            Account customer = new Account(Name='Coverage Action Test Account');
            insert customer;
            Date today = Date.today();
            List<Coverage_Plan__c> plans = new List<Coverage_Plan__c>{
                plan(customer.Id, 'Current', 'Active', today.addDays(-1), today.addDays(30)),
                plan(customer.Id, 'Past', 'Active', today.addDays(-30), today.addDays(-1)),
                plan(customer.Id, 'Future', 'Active', today.addDays(1), today.addDays(30)),
                plan(customer.Id, 'Cancelled', 'Cancelled', today.addDays(-1), today.addDays(30)),
                plan(customer.Id, 'Boundary', 'Active', today, today)
            };
            insert plans;
            List<Equipment__c> units = new List<Equipment__c>();
            for (Integer i=0; i<plans.size(); i++) {
                units.add(new Equipment__c(Account__c=customer.Id, Serial_Number__c='COV-'+i,
                    Status__c='Installed', Current_Coverage_Plan__c=plans[i].Id));
            }
            units.add(new Equipment__c(Account__c=customer.Id, Serial_Number__c='COV-NONE', Status__c='Installed'));
            insert units;
        }
    }

    private static Coverage_Plan__c plan(Id accountId, String name, String status, Date startDate, Date endDate) {
        return new Coverage_Plan__c(Account__c=accountId, Name=name, Status__c=status,
            Service_Level__c='Standard', Start_Date__c=startDate, End_Date__c=endDate);
    }

    private static EquipmentCoverageAction.Request request(String serial) {
        EquipmentCoverageAction.Request value = new EquipmentCoverageAction.Request();
        value.serialNumber=serial;
        return value;
    }

    private static User actor(String alias) {
        return [SELECT Id FROM User WHERE Alias=:alias LIMIT 1];
    }

    private static void assertUnavailable(EquipmentCoverageAction.Result value) {
        Assert.isFalse(value.coverageAvailable);
        Assert.isNull(value.coveragePosition);
        Assert.isNull(value.coverageEndDate);
        Assert.areEqual(Label.AI_Coverage_Unavailable, value.message);
    }

    @IsTest
    static void returnsFormulaCompatiblePositionsAndDates() {
        System.runAs(actor('a6allow')) {
            Test.startTest();
            List<EquipmentCoverageAction.Result> actual = EquipmentCoverageAction.getCoverage(
                new List<EquipmentCoverageAction.Request>{request(' cov-0 '), request('COV-1'),
                    request('COV-2'), request('COV-3'), request('COV-4'), request('COV-NONE')});
            Test.stopTest();
            List<String> expected = new List<String>{'Covered','Expired','Not Covered','Not Covered','Covered','Not Covered'};
            for (Integer i=0; i<expected.size(); i++) {
                Assert.isTrue(actual[i].coverageAvailable, 'Row '+i);
                Assert.areEqual(expected[i], actual[i].coveragePosition, 'Row '+i);
                Assert.isNull(actual[i].message);
            }
            Assert.areEqual(Date.today().addDays(30), actual[0].coverageEndDate);
            Assert.areEqual(Date.today().addDays(-1), actual[1].coverageEndDate);
            Assert.areEqual(Date.today(), actual[4].coverageEndDate);
            Assert.isNull(actual[5].coverageEndDate);
        }
    }

    @IsTest
    static void handlesMissingUnknownAndInjectionInputsWithoutDisclosure() {
        System.runAs(actor('a6allow')) {
            Test.startTest();
            List<EquipmentCoverageAction.Result> actual = EquipmentCoverageAction.getCoverage(
                new List<EquipmentCoverageAction.Request>{null, request(' '), request('UNKNOWN'),
                    request('\' OR Name != \'')});
            Assert.areEqual(0, EquipmentCoverageAction.getCoverage(null).size());
            Assert.areEqual(0, EquipmentCoverageAction.getCoverage(new List<EquipmentCoverageAction.Request>()).size());
            Test.stopTest();
            for (Integer i=0; i<2; i++) {
                Assert.isFalse(actual[i].coverageAvailable);
                Assert.areEqual(Label.AI_Coverage_Serial_Required, actual[i].message);
                Assert.isNull(actual[i].coveragePosition);
                Assert.isNull(actual[i].coverageEndDate);
            }
            assertUnavailable(actual[2]);
            assertUnavailable(actual[3]);
        }
    }

    @IsTest
    static void deniesCoverageWithoutAccountRead() {
        System.runAs(actor('a6noacc')) {
            Assert.isFalse(Schema.sObjectType.Account.isAccessible(), 'Negative user must lack Account Read.');
            Test.startTest();
            List<EquipmentCoverageAction.Result> actual = EquipmentCoverageAction.getCoverage(
                new List<EquipmentCoverageAction.Request>{request('COV-0'), request('UNKNOWN')});
            Test.stopTest();
            assertUnavailable(actual[0]);
            assertUnavailable(actual[1]);
        }
    }

    @IsTest
    static void deniesCoverageWithoutSerialFieldRead() {
        System.runAs(actor('a6nofld')) {
            Assert.isFalse(Equipment__c.Serial_Number__c.getDescribe().isAccessible(), 'Negative user must lack serial FLS.');
            Test.startTest();
            EquipmentCoverageAction.Result actual = EquipmentCoverageAction.getCoverage(
                new List<EquipmentCoverageAction.Request>{request('COV-0')})[0];
            Test.stopTest();
            assertUnavailable(actual);
        }
    }

    @IsTest
    static void preservesTwoHundredInputResultsWithoutLoopQueriesOrDml() {
        List<EquipmentCoverageAction.Request> inputs = new List<EquipmentCoverageAction.Request>();
        for (Integer i=0; i<200; i++) inputs.add(request(Math.mod(i,2)==0 ? 'COV-0' : 'COV-1'));
        System.runAs(actor('a6allow')) {
            Test.startTest();
            List<EquipmentCoverageAction.Result> actual = EquipmentCoverageAction.getCoverage(inputs);
            Integer queryCount = Limits.getQueries();
            Integer dmlCount = Limits.getDmlStatements();
            Test.stopTest();
            Assert.areEqual(200, actual.size());
            for (Integer i=0; i<200; i++) {
                Assert.isTrue(actual[i].coverageAvailable);
                Assert.areEqual(Math.mod(i,2)==0 ? 'Covered' : 'Expired', actual[i].coveragePosition);
            }
            Assert.isTrue(queryCount<=3, 'At most three bulk queries.');
            Assert.areEqual(0, dmlCount, 'Lookup must be read-only.');
        }
    }
}
