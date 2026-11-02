@IsTest
private class ServiceCaseCreationFlowTest {
    @TestSetup
    static void setup() {
        PermissionSet baseline = [
            SELECT ProfileId FROM PermissionSet
            WHERE IsOwnedByProfile=true AND Profile.UserLicense.Name='Salesforce'
                AND PermissionsModifyAllData=false AND PermissionsViewAllData=false
                AND Id NOT IN (SELECT ParentId FROM ObjectPermissions
                    WHERE SobjectType='Case' AND PermissionsCreate=true)
                AND Id NOT IN (SELECT ParentId FROM ObjectPermissions
                    WHERE SobjectType='Account' AND PermissionsRead=true)
            LIMIT 1
        ];
        List<User> people = new List<User>();
        for (String alias : new List<String>{'a7allow','a7deny'}) {
            people.add(new User(Alias=alias, LastName=alias,
                Email=alias+'@example.test',
                Username=alias+'.'+UserInfo.getOrganizationId()+'.'+Datetime.now().getTime()+'@example.test',
                ProfileId=baseline.ProfileId, TimeZoneSidKey='Europe/Brussels',
                LocaleSidKey='en_US', EmailEncodingKey='UTF-8', LanguageLocaleKey='en_US'));
        }
        insert people;
        Id createSet = [SELECT Id FROM PermissionSet WHERE Name='HES_Case_Creation'].Id;
        Id readSet = [SELECT Id FROM PermissionSet WHERE Name='HES_Coverage_Lookup'].Id;
        PermissionSet caseRead = new PermissionSet(Name='AI07_Case_Read_Test',Label='AI07 Case Read Test');
        insert caseRead;
        insert new ObjectPermissions(ParentId=caseRead.Id,SobjectType='Case',PermissionsRead=true);
        insert new List<PermissionSetAssignment>{
            new PermissionSetAssignment(AssigneeId=people[0].Id, PermissionSetId=createSet),
            new PermissionSetAssignment(AssigneeId=people[1].Id, PermissionSetId=readSet),
            new PermissionSetAssignment(AssigneeId=people[1].Id, PermissionSetId=caseRead.Id)
        };
        Id regionalGroup = [SELECT Id FROM Group WHERE Type='Regular' AND DeveloperName='Dispatchers_Benelux'].Id;
        insert new List<GroupMember>{
            new GroupMember(GroupId=regionalGroup, UserOrGroupId=people[0].Id),
            new GroupMember(GroupId=regionalGroup, UserOrGroupId=people[1].Id)
        };
        System.runAs(new User(Id=UserInfo.getUserId())) {
            List<Account> accounts = new List<Account>{
                new Account(Name='AI07 Flow Test Customer', Region__c='Benelux'),
                new Account(Name='AI07 Flow Other Customer', Region__c='Benelux')
            };
            insert accounts;
            insert new Equipment__c(Account__c=accounts[0].Id, Serial_Number__c='AI07-TEST-SERIAL', Status__c='Installed');
        }
    }

    private static User actor(String alias) {
        return [SELECT Id FROM User WHERE Alias=:alias LIMIT 1];
    }

    private static Map<String,Object> details(String subject, Boolean linkEquipment) {
        Account customer = [SELECT Id FROM Account WHERE Name='AI07 Flow Test Customer'];
        Map<String,Object> input = new Map<String,Object>{
            'accountId'=>String.valueOf(customer.Id),
            'caseSubject'=>subject,
            'caseDescription'=>'Controller leaks during startup; customer requested a service visit.'
        };
        if (linkEquipment) input.put('equipmentId',String.valueOf([
            SELECT Id FROM Equipment__c WHERE Serial_Number__c='AI07-TEST-SERIAL'].Id));
        return input;
    }

    private static Flow.Interview.Create_Service_Case run(Map<String,Object> input) {
        Flow.Interview.Create_Service_Case interview = new Flow.Interview.Create_Service_Case(input);
        interview.start();
        return interview;
    }

    @IsTest
    static void createsLinkedTechnicalCaseAndReturnsGeneratedNumber() {
        Map<String,Object> input=details('AI07 linked flow case',true);
        Flow.Interview.Create_Service_Case interview;
        System.runAs(actor('a7allow')) {
            Assert.isTrue(Schema.sObjectType.Case.isCreateable());
            Test.startTest();
            interview=run(input);
            Test.stopTest();
        }
        Assert.areEqual(true,interview.getVariableValue('caseCreated'));
        Case saved=[SELECT CaseNumber, AccountId, Equipment__c, Subject, Description, Status,
            Priority, Origin, Region__c, OwnerId, RecordType.DeveloperName FROM Case
            WHERE Subject='AI07 linked flow case'];
        Assert.areEqual(saved.CaseNumber,interview.getVariableValue('caseNumber'));
        Assert.areEqual(input.get('accountId'),String.valueOf(saved.AccountId));
        Assert.areEqual(input.get('equipmentId'),String.valueOf(saved.Equipment__c));
        Assert.areEqual(input.get('caseDescription'),saved.Description);
        Assert.areEqual('Technical',saved.RecordType.DeveloperName);
        Assert.areEqual('New',saved.Status);
        Assert.areEqual('Medium',saved.Priority);
        Assert.areEqual('Agentforce',saved.Origin);
        Assert.areEqual('Benelux',saved.Region__c);
        Assert.areEqual([SELECT Id FROM Group WHERE DeveloperName='Benelux_Technical' AND Type='Queue'].Id,saved.OwnerId);
    }

    @IsTest
    static void createsAccountCaseWithoutEquipment() {
        Map<String,Object> input=details('AI07 account flow case',false);
        Flow.Interview.Create_Service_Case interview;
        System.runAs(actor('a7allow')) {
            Test.startTest();
            interview=run(input);
            Test.stopTest();
        }
        Assert.areEqual(true,interview.getVariableValue('caseCreated'));
        Case saved=[SELECT CaseNumber, Equipment__c FROM Case WHERE Subject='AI07 account flow case'];
        Assert.areEqual(saved.CaseNumber,interview.getVariableValue('caseNumber'));
        Assert.isNull(saved.Equipment__c);
    }

    @IsTest
    static void rejectsMissingIssueDetails() {
        Map<String,Object> input=details('AI07 missing details',false);
        input.remove('caseDescription');
        System.runAs(actor('a7allow')) {
            Test.startTest();
            Flow.Interview.Create_Service_Case interview=run(input);
            Test.stopTest();
            Assert.areEqual(false,interview.getVariableValue('caseCreated'));
            Assert.isNull(interview.getVariableValue('caseNumber'));
            Assert.areEqual(Label.AI_Case_Input_Required,interview.getVariableValue('message'));
        }
        Assert.areEqual(0,[SELECT COUNT() FROM Case WHERE Subject='AI07 missing details']);
    }

    @IsTest
    static void rejectsEquipmentForAnotherAccount() {
        Map<String,Object> input=details('AI07 mismatched equipment',true);
        input.put('accountId',String.valueOf([SELECT Id FROM Account WHERE Name='AI07 Flow Other Customer'].Id));
        System.runAs(actor('a7allow')) {
            Test.startTest();
            Flow.Interview.Create_Service_Case interview=run(input);
            Test.stopTest();
            Assert.areEqual(false,interview.getVariableValue('caseCreated'));
            Assert.isNull(interview.getVariableValue('caseNumber'));
            Assert.areEqual(Label.AI_Case_Equipment_Unavailable,interview.getVariableValue('message'));
        }
        Assert.areEqual(0,[SELECT COUNT() FROM Case WHERE Subject='AI07 mismatched equipment']);
    }

    @IsTest
    static void deniesCreationWithoutCaseCreatePermission() {
        Map<String,Object> input=details('AI07 denied creation',false);
        System.runAs(actor('a7deny')) {
            Assert.isFalse(Schema.sObjectType.Case.isCreateable());
            Test.startTest();
            Flow.Interview.Create_Service_Case interview=run(input);
            Test.stopTest();
            Assert.areEqual(false,interview.getVariableValue('caseCreated'));
            Assert.isNull(interview.getVariableValue('caseNumber'));
            Assert.areEqual(Label.AI_Case_Create_Failed,interview.getVariableValue('message'));
        }
        Assert.areEqual(0,[SELECT COUNT() FROM Case WHERE Subject='AI07 denied creation']);
    }
}
