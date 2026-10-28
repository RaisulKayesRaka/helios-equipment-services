@IsTest
private class CaseSchedulingServiceTest {
    private static final Date MONDAY = Date.newInstance(2026, 12, 7);

    @TestSetup static void setupUsers() {
        List<PermissionSet> profiles = [
            SELECT ProfileId FROM PermissionSet
            WHERE IsOwnedByProfile = true AND PermissionsModifyAllData = false
                AND PermissionsViewAllData = false
                AND Id IN (SELECT ParentId FROM FieldPermissions
                    WHERE Field = 'User.Daily_Working_Hours__c' AND PermissionsRead = true)
            LIMIT 1
        ];
        System.assertEquals(1, profiles.size(), 'A restricted profile with engineer field access is required');
        List<User> people = new List<User>();
        for (Integer i = 0; i < 22; i++) {
            String alias = i == 20 ? 'cap3act' : i == 21 ? 'cap3deny' : 'cap3e' + i;
            people.add(new User(Alias = alias, LastName = 'Scheduling Test ' + i,
                Email = alias + '@example.test',
                Username = alias + '.' + UserInfo.getOrganizationId() + '.'
                    + Datetime.now().getTime() + '@example.test',
                ProfileId = profiles[0].ProfileId, TimeZoneSidKey = 'America/Los_Angeles',
                LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US',
                Daily_Working_Hours__c = 8, Is_Scheduled__c = true));
        }
        insert people;
        Id dispatcher = [SELECT Id FROM PermissionSet WHERE Name = 'HES_Service_Dispatcher'].Id;
        insert new PermissionSetAssignment(AssigneeId = people[20].Id, PermissionSetId = dispatcher);
    }

    private static User actor() {
        return [SELECT Id FROM User WHERE Alias = 'cap3act' LIMIT 1];
    }

    private static List<User> engineers() {
        return [SELECT Id, Daily_Working_Hours__c, Is_Scheduled__c
                FROM User WHERE Alias LIKE 'cap3e%' ORDER BY Alias];
    }

    private static void weekdays() {
        CaseSchedulingService.assignmentDateOverride = MONDAY;
        CaseSchedulingService.workingDatesOverride = new Set<Date>();
        for (Integer i = 0; i < 60; i++) {
            if (Math.mod(i, 7) < 5) {
                CaseSchedulingService.workingDatesOverride.add(MONDAY.addDays(i));
            }
        }
    }

    private static Case makeCase(Id owner, Decimal effort) {
        Case item = new Case(Subject = 'Allocation test', OwnerId = owner, Status = 'New',
            Origin = 'Phone', Region__c = 'Benelux', Estimated_Effort_Hours__c = effort,
            RecordTypeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName()
                .get('Technical').getRecordTypeId());
        insert item;
        return item;
    }

    private static void shareCases(List<Case> items) {
        Id dispatcher = actor().Id;
        List<CaseShare> shares = new List<CaseShare>();
        for (Case item : items) {
            shares.add(new CaseShare(CaseId = item.Id, UserOrGroupId = dispatcher,
                CaseAccessLevel = 'Edit', RowCause = Schema.CaseShare.RowCause.Manual));
        }
        insert shares;
    }

    private static List<Case_to_Capacity_Mapping__c> segments(Id caseId) {
        return [SELECT Work_Date__c, Planned_Hours__c, Capacity__c, Capacity__r.Capacity_Date__c
                FROM Case_to_Capacity_Mapping__c WHERE Case__c = :caseId ORDER BY Work_Date__c];
    }

    @IsTest static void straightforwardAndRepeated() {
        weekdays();
        Case item = makeCase(engineers()[0].Id, 11);
        shareCases(new List<Case>{item});
        Test.startTest();
        System.runAs(actor()) {
            CaseSchedulingService.planCases(new Set<Id>{item.Id});
            CaseSchedulingService.planCases(new Set<Id>{item.Id});
            CaseSchedulingService.planCases(null);
            CaseSchedulingService.planCases(new Set<Id>());
        }
        Test.stopTest();
        List<Case_to_Capacity_Mapping__c> work = segments(item.Id);
        System.assertEquals(2, work.size());
        System.assertEquals(MONDAY, work[0].Work_Date__c);
        System.assertEquals(8, work[0].Planned_Hours__c);
        System.assertEquals(3, work[1].Planned_Hours__c);
        Case saved = [SELECT Scheduling_Status__c, Total_Planned_Hours__c,
            Planned_Start_Date__c, Planned_Finish_Date__c FROM Case WHERE Id = :item.Id];
        System.assertEquals('Scheduled', saved.Scheduling_Status__c);
        System.assertEquals(11, saved.Total_Planned_Hours__c);
        System.assertEquals(MONDAY, saved.Planned_Start_Date__c);
        System.assertEquals(MONDAY.addDays(1), saved.Planned_Finish_Date__c);
    }

    @IsTest static void hiddenBookingAndLegacyCapacity() {
        weekdays();
        Id engineer = engineers()[0].Id;
        Case other = makeCase(engineer, 5);
        Capacity__c capacity = new Capacity__c(Engineer__c = engineer, Capacity_Date__c = MONDAY,
            Available_Hours__c = 8, Unique_Key__c = 'legacy-key');
        insert capacity;
        Case_to_Capacity_Mapping__c booked = new Case_to_Capacity_Mapping__c(
            Case__c = other.Id, Capacity__c = capacity.Id, Work_Date__c = MONDAY, Planned_Hours__c = 5);
        insert booked;
        Case item = makeCase(engineer, 11);
        shareCases(new List<Case>{item});
        System.runAs(actor()) {
            System.assertEquals(0, [SELECT count() FROM Case WHERE Id = :other.Id]);
            CaseSchedulingService.planCases(new Set<Id>{item.Id});
        }
        List<Case_to_Capacity_Mapping__c> work = segments(item.Id);
        System.assertEquals(3, work[0].Planned_Hours__c);
        System.assertEquals(8, work[1].Planned_Hours__c);
        System.assertEquals(capacity.Id, work[0].Capacity__c);
        System.assertEquals(5, [SELECT Planned_Hours__c FROM Case_to_Capacity_Mapping__c WHERE Id = :booked.Id].Planned_Hours__c);
        System.assertEquals('legacy-key', [SELECT Unique_Key__c FROM Capacity__c WHERE Id = :capacity.Id].Unique_Key__c);
    }

    @IsTest static void partTimeAllocation() {
        User engineer = engineers()[0];
        engineer.Daily_Working_Hours__c = 6;
        update engineer;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            weekdays();
            Case item = makeCase(engineer.Id, 11);
            shareCases(new List<Case>{item});
            System.runAs(actor()) { CaseSchedulingService.planCases(new Set<Id>{item.Id}); }
            List<Case_to_Capacity_Mapping__c> work = segments(item.Id);
            System.assertEquals(6, work[0].Planned_Hours__c);
            System.assertEquals(5, work[1].Planned_Hours__c);
        }
    }

    @IsTest static void actualCalendarHolidayAndTimezone() {
        CaseSchedulingService.assignmentDateOverride = Date.newInstance(2026, 12, 23);
        Case item = makeCase(engineers()[0].Id, 20);
        shareCases(new List<Case>{item});
        System.runAs(actor()) { CaseSchedulingService.planCases(new Set<Id>{item.Id}); }
        List<Case_to_Capacity_Mapping__c> work = segments(item.Id);
        System.assertEquals(3, work.size(), 'Configured holiday and weekend must be excluded');
        System.assertEquals(Date.newInstance(2026, 12, 23), work[0].Work_Date__c);
        System.assertEquals(Date.newInstance(2026, 12, 25), work[1].Work_Date__c);
        System.assertEquals(Date.newInstance(2026, 12, 28), work[2].Work_Date__c);
        System.assertEquals(8, work[0].Planned_Hours__c);
        System.assertEquals(8, work[1].Planned_Hours__c);
        System.assertEquals(4, work[2].Planned_Hours__c);
        TimeZone zone = TimeZone.getTimeZone('Europe/Brussels');
        Long springHours = (CaseSchedulingService.localMidnight(Date.newInstance(2026, 3, 30), zone).getTime()
            - CaseSchedulingService.localMidnight(Date.newInstance(2026, 3, 29), zone).getTime()) / 3600000;
        System.assertEquals(23, springHours);
        Long autumnHours = (CaseSchedulingService.localMidnight(Date.newInstance(2026, 10, 26), zone).getTime()
            - CaseSchedulingService.localMidnight(Date.newInstance(2026, 10, 25), zone).getTime()) / 3600000;
        System.assertEquals(25, autumnHours);
    }

    @IsTest static void horizonAndZeroCapacity() {
        weekdays();
        Id engineer = engineers()[0].Id;
        List<Capacity__c> capacity = new List<Capacity__c>{
            new Capacity__c(Engineer__c=engineer, Capacity_Date__c=MONDAY, Available_Hours__c=0),
            new Capacity__c(Engineer__c=engineer, Capacity_Date__c=MONDAY.addDays(1), Available_Hours__c=2)
        };
        insert capacity;
        Case item = makeCase(engineer, 600);
        shareCases(new List<Case>{item});
        System.runAs(actor()) { CaseSchedulingService.planCases(new Set<Id>{item.Id}); }
        List<Case_to_Capacity_Mapping__c> work = segments(item.Id);
        System.assertEquals(MONDAY.addDays(1), work[0].Work_Date__c);
        System.assertEquals(2, work[0].Planned_Hours__c);
        System.assertEquals(MONDAY.addDays(59), work[work.size()-1].Work_Date__c);
        for (Case_to_Capacity_Mapping__c block : work) {
            System.assert(block.Planned_Hours__c > 0);
            System.assert(block.Work_Date__c <= MONDAY.addDays(59));
            System.assertEquals(block.Work_Date__c, block.Capacity__r.Capacity_Date__c);
        }
        System.assertEquals('Unplaceable', [SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
        System.assert(work.size() > 0);
    }

    @IsTest static void nonWorkingStartAndNoWorkingDays() {
        weekdays();
        CaseSchedulingService.assignmentDateOverride = MONDAY.addDays(5);
        Case item = makeCase(engineers()[0].Id, 8);
        shareCases(new List<Case>{item});
        System.runAs(actor()) { CaseSchedulingService.planCases(new Set<Id>{item.Id}); }
        System.assertEquals(MONDAY.addDays(7), segments(item.Id)[0].Work_Date__c);
        CaseSchedulingService.workingDatesOverride.clear();
        Case impossible = makeCase(engineers()[1].Id, 8);
        shareCases(new List<Case>{impossible});
        System.runAs(actor()) { CaseSchedulingService.planCases(new Set<Id>{impossible.Id}); }
        System.assertEquals(0, segments(impossible.Id).size());
        System.assertEquals('Unplaceable', [SELECT Scheduling_Status__c FROM Case WHERE Id=:impossible.Id].Scheduling_Status__c);
    }

    @IsTest static void deniedAndDuplicateInputs() {
        weekdays();
        Id engineer = engineers()[0].Id;
        Case item = makeCase(engineer, 11);
        System.runAs(actor()) {
            try { CaseSchedulingService.planCases(new Set<Id>{item.Id}); System.assert(false); }
            catch (CaseSchedulingService.SchedulingException problem) {
                System.assertEquals(System.Label.Case_Scheduling_Error, problem.getMessage());
            }
        }
        shareCases(new List<Case>{item});
        User denied = [SELECT Id FROM User WHERE Alias='cap3deny' LIMIT 1];
        System.runAs(denied) {
            try { CaseSchedulingService.planCases(new Set<Id>{item.Id}); System.assert(false); }
            catch (CaseSchedulingService.SchedulingException problem) {
                System.assertEquals(System.Label.Case_Scheduling_Error, problem.getMessage());
            }
        }
        List<Capacity__c> duplicate = new List<Capacity__c>{
            new Capacity__c(Engineer__c=engineer, Capacity_Date__c=MONDAY, Available_Hours__c=8),
            new Capacity__c(Engineer__c=engineer, Capacity_Date__c=MONDAY, Available_Hours__c=8)
        };
        insert duplicate;
        System.runAs(actor()) {
            try { CaseSchedulingService.planCases(new Set<Id>{item.Id}); System.assert(false); }
            catch (CaseSchedulingService.SchedulingException problem) {
                System.assertEquals(System.Label.Case_Scheduling_Error, problem.getMessage());
            }
        }
        System.assertEquals(0, segments(item.Id).size());
    }

    @IsTest static void optedOutAndIneligibleCases() {
        User engineer = engineers()[0];
        engineer.Is_Scheduled__c = false;
        update engineer;
        System.runAs(new User(Id=UserInfo.getUserId())) {
            weekdays();
            Case optedOut = makeCase(engineer.Id, 11);
            optedOut.Scheduling_Status__c = 'Scheduled';
            optedOut.Needs_Replanning__c = true;
            update optedOut;
            Case bill = new Case(Subject='Billing exclusion',OwnerId=engineer.Id,Status='New',Origin='Phone',
                RecordTypeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Billing').getRecordTypeId());
            Case closed = new Case(Subject='Closed exclusion',OwnerId=engineer.Id,Status='Closed',Origin='Phone',
                Closure_Reason__c='Junk',Estimated_Effort_Hours__c=11,
                RecordTypeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Technical').getRecordTypeId());
            insert new List<Case>{bill,closed};
            shareCases(new List<Case>{optedOut,bill,closed});
            System.runAs(actor()) {CaseSchedulingService.planCases(new Set<Id>{optedOut.Id,bill.Id,closed.Id});}
            Case saved=[SELECT Scheduling_Status__c,Needs_Replanning__c FROM Case WHERE Id=:optedOut.Id];
            System.assertEquals('Unscheduled',saved.Scheduling_Status__c);
            System.assertEquals(false,saved.Needs_Replanning__c);
            System.assertEquals(0,[SELECT count() FROM Case_to_Capacity_Mapping__c]);
            System.assertEquals(0,[SELECT count() FROM Capacity__c]);
        }
    }

    @IsTest static void writeFailureRollsBack() {
        weekdays();
        List<User> users=engineers();
        // A foreign legacy row occupying the generated key must fail safely, never be overwritten.
        Capacity__c foreign=new Capacity__c(Engineer__c=users[1].Id,Capacity_Date__c=MONDAY,
            Available_Hours__c=8,Unique_Key__c=String.valueOf(users[0].Id)+'_'+String.valueOf(MONDAY));
        insert foreign;
        Case item=makeCase(users[0].Id,11);
        shareCases(new List<Case>{item});
        System.runAs(actor()) {
            try {CaseSchedulingService.planCases(new Set<Id>{item.Id});System.assert(false);}
            catch(CaseSchedulingService.SchedulingException problem){
                System.assertEquals(System.Label.Case_Scheduling_Error,problem.getMessage());
            }
        }
        System.assertEquals(1,[SELECT count() FROM Capacity__c]);
        System.assertEquals(0,segments(item.Id).size());
        System.assertEquals('Unscheduled',[SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
    }

    @IsTest static void bulkSharedCapacity() {
        weekdays();
        List<User> users = engineers();
        List<Case> items = new List<Case>();
        Id typeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Technical').getRecordTypeId();
        for (Integer i=0; i<200; i++) {
            items.add(new Case(Subject='Bulk allocation '+i, OwnerId=users[Math.mod(i,20)].Id,
                Status='New', Origin='Phone', Region__c='Benelux', RecordTypeId=typeId,
                Estimated_Effort_Hours__c=11));
        }
        insert items;
        shareCases(items);
        Set<Id> ids = new Map<Id,Case>(items).keySet();
        Test.startTest();
        System.runAs(actor()) {
            CaseSchedulingService.planCases(ids);
            System.assert(Limits.getQueries() < 20);
            System.assert(Limits.getDmlStatements() < 10);
        }
        Test.stopTest();
        for (Case item : [SELECT Total_Planned_Hours__c,Scheduling_Status__c FROM Case WHERE Id IN :ids]) {
            System.assertEquals(11,item.Total_Planned_Hours__c);
            System.assertEquals('Scheduled',item.Scheduling_Status__c);
        }
        for (Capacity__c capacity : [SELECT Planned_Hours__c,Available_Hours__c FROM Capacity__c]) {
            System.assert(capacity.Planned_Hours__c <= capacity.Available_Hours__c);
        }
    }
}