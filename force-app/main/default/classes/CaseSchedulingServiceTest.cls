@IsTest
private class CaseSchedulingServiceTest {
    @IsTest static void nightlyExclusionsOptOutAndPermissions() {
        weekdays();
        List<User> people = engineers();
        Case item=makeCase(people[0].Id,8);
        shareCases(new List<Case>{item});
        Case_to_Capacity_Mapping__c past=book(item,people[0].Id,MONDAY.addDays(-1),2);
        book(item,people[0].Id,MONDAY,3);
        book(item,people[0].Id,MONDAY.addDays(1),3);
        System.runAs(people[0]) {
            System.assert(!Case_to_Capacity_Mapping__c.Completed__c.getDescribe().isUpdateable());
            Boolean denied=false;
            try { update as user new Case_to_Capacity_Mapping__c(Id=past.Id,Completed__c=true); }
            catch (Exception expected) { denied=true; }
            System.assert(denied);
        }
        people[0].Is_Scheduled__c=false;
        System.runAs(new User(Id=UserInfo.getUserId())) { update people[0]; }
        Test.startTest();
        System.runAs(actor()) { CaseSchedulingService.rollForward(new List<Id>{item.Id}); }
        Test.stopTest();
        System.assertEquals(3,segments(item.Id).size());
        Case saved=[SELECT Scheduling_Status__c,Needs_Replanning__c FROM Case WHERE Id=:item.Id];
        System.assertEquals('Unscheduled',saved.Scheduling_Status__c);
        System.assert(saved.Needs_Replanning__c);
        Case closed=makeCase(people[1].Id,2);
        shareCases(new List<Case>{closed});
        book(closed,people[1].Id,Date.today().addDays(-1),2);
        closed.Status='Closed';closed.Closure_Reason__c='Junk';update closed;
        System.runAs(actor()) { CaseSchedulingService.rollForward(new List<Id>{closed.Id}); }
        System.assertEquals(1,segments(closed.Id).size(),'Nightly must leave closed-case history untouched');
    }

    @IsTest static void nightlyWriteFailureRetainsBacklog() {
        weekdays();
        Case item=makeCase(engineers()[0].Id,8);
        book(item,item.OwnerId,MONDAY.addDays(-1),8);
        User denied=[SELECT Id FROM User WHERE Alias='cap3deny' LIMIT 1];
        Id role=[SELECT Id FROM CaseTeamRole WHERE Name='Scheduling Test Access'].Id;
        insert new CaseTeamMember(ParentId=item.Id,MemberId=denied.Id,TeamRoleId=role);
        Boolean failed=false;
        Test.startTest();
        System.runAs(denied) {
            try { CaseSchedulingService.rollForward(new List<Id>{item.Id}); }
            catch(CaseSchedulingService.SchedulingException expected) {
                failed=true;System.assertEquals(System.Label.Case_Nightly_Maintenance_Error,expected.getMessage());
            }
        }
        Test.stopTest();
        System.assert(failed);
        System.assertEquals(1,segments(item.Id).size());
        System.assertEquals(MONDAY.addDays(-1),segments(item.Id)[0].Work_Date__c);
    }

    @IsTest static void nightlyRolloverPreservesCompletionAndEngineer() {
        weekdays();
        List<User> people = engineers();
        Case item = makeCase(people[1].Id, 18);
        shareCases(new List<Case>{item});
        Case_to_Capacity_Mapping__c done = book(item, people[0].Id, MONDAY.addDays(-2), 2);
        System.runAs(actor()) {
            update as user new Case_to_Capacity_Mapping__c(Id=done.Id, Completed__c=true);
        }
        book(item, people[0].Id, MONDAY.addDays(-1), 11);
        book(item, people[1].Id, MONDAY, 5);
        shareCases(new List<Case>{item});
        Test.startTest();
        System.runAs(actor()) { CaseSchedulingService.rollForward(new List<Id>{item.Id}); }
        Test.stopTest();
        System.assertEquals(1, [SELECT COUNT() FROM Case_to_Capacity_Mapping__c WHERE Id=:done.Id AND Completed__c=true WITH SYSTEM_MODE]);
        List<Case_to_Capacity_Mapping__c> moved = [SELECT Work_Date__c, Planned_Hours__c,
            Capacity__r.Engineer__c FROM Case_to_Capacity_Mapping__c WHERE Case__c=:item.Id
            AND Work_Date__c>=:MONDAY AND Capacity__r.Engineer__c=:people[0].Id ORDER BY Work_Date__c];
        System.assertEquals(2, moved.size());
        System.assertEquals(8, moved[0].Planned_Hours__c);
        System.assertEquals(3, moved[1].Planned_Hours__c);
        Case saved = [SELECT Total_Planned_Hours__c, Needs_Replanning__c FROM Case WHERE Id=:item.Id];
        System.assertEquals(18, saved.Total_Planned_Hours__c);
        System.assert(saved.Needs_Replanning__c);
        Integer countBefore = segments(item.Id).size();
        System.runAs(actor()) { CaseSchedulingService.rollForward(new List<Id>{item.Id}); }
        System.assertEquals(countBefore, segments(item.Id).size());
    }

    @IsTest static void nightlyBacklogAndHorizon() {
        weekdays();
        List<User> people = engineers();
        List<Case> cases = new List<Case>();
        Id technical = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Technical').getRecordTypeId();
        for (Integer i=0; i<100; i++) cases.add(new Case(Subject='Nightly backlog', OwnerId=people[0].Id,
            Status='New', Origin='Phone', Region__c='Benelux', Estimated_Effort_Hours__c=8, RecordTypeId=technical));
        insert cases;
        Capacity__c oldCapacity = new Capacity__c(Engineer__c=people[0].Id,Capacity_Date__c=MONDAY.addDays(-1),Available_Hours__c=8);
        insert oldCapacity;
        List<Case_to_Capacity_Mapping__c> backlog = new List<Case_to_Capacity_Mapping__c>();
        for (Case item : cases) for (Integer n=0;n<4;n++) backlog.add(new Case_to_Capacity_Mapping__c(
            Case__c=item.Id,Capacity__c=oldCapacity.Id,Work_Date__c=MONDAY.addDays(-1),Planned_Hours__c=2));
        insert backlog;
        shareCases(cases);
        Set<Id> ids = new Map<Id,Case>(cases).keySet();
        Test.startTest();
        System.runAs(actor()) { CaseSchedulingService.rollForward(new List<Id>(ids)); }
        Test.stopTest();
        Decimal total = 0;
        for (Case item : [SELECT Total_Planned_Hours__c,Needs_Replanning__c FROM Case WHERE Id IN :ids]) {
            total += item.Total_Planned_Hours__c;
            System.assert(item.Needs_Replanning__c);
        }
        System.assertEquals(800,total);
        System.assert([SELECT COUNT() FROM Case WHERE Id IN :ids AND Scheduling_Status__c='Unplaceable']>0);
        System.assert([SELECT COUNT() FROM Case_to_Capacity_Mapping__c WHERE Case__c IN :ids AND Work_Date__c<:MONDAY]>0);
        for (Capacity__c capacity : [SELECT Available_Hours__c,Planned_Hours__c FROM Capacity__c WHERE Capacity_Date__c>=:MONDAY])
            System.assert(capacity.Planned_Hours__c<=capacity.Available_Hours__c);
    }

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
        Id fieldEngineer = [SELECT Id FROM PermissionSet WHERE Name = 'HES_Field_Engineer'].Id;
        insert new PermissionSetAssignment(AssigneeId = people[0].Id, PermissionSetId = fieldEngineer);
        PermissionSet limited = new PermissionSet(Name='CAP05_No_Delete_Test', Label='CAP05 No Delete Test');
        insert limited;
        List<ObjectPermissions> grants = new List<ObjectPermissions>();
        for (String objectName : new List<String>{'Case','Capacity__c','Case_to_Capacity_Mapping__c'}) {
            grants.add(new ObjectPermissions(ParentId=limited.Id, SobjectType=objectName,
                PermissionsRead=true, PermissionsCreate=true, PermissionsEdit=true,
                PermissionsDelete=false, PermissionsViewAllRecords=false, PermissionsModifyAllRecords=false));
        }
        insert grants;
        insert new List<FieldPermissions>{
            new FieldPermissions(ParentId=limited.Id, SobjectType='Case', Field='Case.Scheduling_Status__c',
                PermissionsRead=true, PermissionsEdit=true),
            new FieldPermissions(ParentId=limited.Id, SobjectType='Case', Field='Case.Needs_Replanning__c',
                PermissionsRead=true, PermissionsEdit=true)
        };
        insert new PermissionSetAssignment(AssigneeId=people[21].Id,PermissionSetId=limited.Id);
        insert new CaseTeamRole(Name='Scheduling Test Access', AccessLevel='Edit',
            PreferencesVisibleInCSP=false);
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
        // Team access survives ownership changes; manual shares do not.
        List<CaseTeamRole> roles = [SELECT Id FROM CaseTeamRole WHERE Name='Scheduling Test Access'];
        System.assertEquals(1, roles.size(), 'Case Team role must be created in test setup');
        CaseTeamRole role = roles[0];
        Set<Id> caseIds = new Map<Id,Case>(items).keySet();
        Set<Id> shared = new Set<Id>();
        for (CaseTeamMember member : [SELECT ParentId FROM CaseTeamMember
                WHERE ParentId IN :caseIds AND MemberId=:dispatcher]) {
            shared.add(member.ParentId);
        }
        List<CaseTeamMember> members = new List<CaseTeamMember>();
        for (Case item : items) {
            if (!shared.contains(item.Id)) {
                members.add(new CaseTeamMember(ParentId=item.Id, MemberId=dispatcher, TeamRoleId=role.Id));
            }
        }
        insert members;
    }

    private static List<Case_to_Capacity_Mapping__c> segments(Id caseId) {
        return [SELECT Work_Date__c, Planned_Hours__c, Capacity__c, Capacity__r.Capacity_Date__c,
                       Capacity__r.Engineer__c
                FROM Case_to_Capacity_Mapping__c WHERE Case__c = :caseId ORDER BY Work_Date__c];
    }

    private static Case assertDerivedValues(Id caseId, User reader) {
        // Independently aggregate the saved work, then prove the persona can read it.
        Decimal total = 0;
        Date firstDay;
        Date lastDay;
        List<Case_to_Capacity_Mapping__c> expected = segments(caseId);
        for (Case_to_Capacity_Mapping__c block : expected) {
            total += block.Planned_Hours__c;
            if (firstDay == null || block.Work_Date__c < firstDay) firstDay = block.Work_Date__c;
            if (lastDay == null || block.Work_Date__c > lastDay) lastDay = block.Work_Date__c;
        }
        Case saved;
        System.runAs(reader) {
            saved = [SELECT Estimated_Effort_Hours__c, Scheduling_Status__c,
                Total_Planned_Hours__c, Planned_Start_Date__c, Planned_Finish_Date__c,
                Outstanding_Effort_Hours__c FROM Case WHERE Id = :caseId WITH USER_MODE];
            List<Case_to_Capacity_Mapping__c> visible = [SELECT Planned_Hours__c, Work_Date__c
                FROM Case_to_Capacity_Mapping__c WHERE Case__c = :caseId WITH USER_MODE];
            System.assertEquals(expected.size(), visible.size(), 'Persona must see all Case work');
        }
        System.assertEquals(total, saved.Total_Planned_Hours__c, 'Case total must match actual work');
        System.assertEquals(firstDay, saved.Planned_Start_Date__c, 'Case start must match earliest work');
        System.assertEquals(lastDay, saved.Planned_Finish_Date__c, 'Case finish must match latest work');
        System.assertEquals(Math.max(saved.Estimated_Effort_Hours__c - total, 0),
            saved.Outstanding_Effort_Hours__c);
        if (saved.Scheduling_Status__c == 'Scheduled') {
            System.assertEquals(saved.Estimated_Effort_Hours__c, total, 'A complete plan must reconcile');
            System.assertEquals(0, saved.Outstanding_Effort_Hours__c);
        }
        return saved;
    }

    private static Case_to_Capacity_Mapping__c book(Case item, Id engineer, Date day, Decimal hours) {
        List<Capacity__c> found = [SELECT Id FROM Capacity__c
            WHERE Engineer__c=:engineer AND Capacity_Date__c=:day];
        Capacity__c capacity;
        if (found.isEmpty()) {
            capacity = new Capacity__c(Engineer__c=engineer,Capacity_Date__c=day,Available_Hours__c=8);
            insert capacity;
        } else { capacity = found[0]; }
        Case_to_Capacity_Mapping__c block = new Case_to_Capacity_Mapping__c(Case__c=item.Id,
            Capacity__c=capacity.Id,Work_Date__c=day,Planned_Hours__c=hours);
        insert block;
        return block;
    }

    private static void reassign(Case item, Id newOwner) {
        item.OwnerId = newOwner;
        System.runAs(actor()) {
            update item;
        }
    }

    private static Id intakeQueue() {
        return [SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='Benelux_Technical' LIMIT 1].Id;
    }

    private static Case assignFromQueue(Id engineer, Decimal effort) {
        Case item=makeCase(intakeQueue(),effort);
        shareCases(new List<Case>{item});
        System.assertEquals(0,segments(item.Id).size(),'Creation must not schedule');
        reassign(item,engineer);
        return item;
    }

    @IsTest static void triggerAssignmentEffortAndUnrelatedEdits() {
        weekdays();
        Case item=assignFromQueue(engineers()[0].Id,11);
        System.assertEquals(11,[SELECT Total_Planned_Hours__c FROM Case WHERE Id=:item.Id].Total_Planned_Hours__c);
        Set<Id> initial=new Map<Id,Case_to_Capacity_Mapping__c>(segments(item.Id)).keySet();
        System.runAs(actor()) {
            item.Subject='A corrected subject';item.Description='Unrelated detail';update item;
            item.Needs_Replanning__c=true;update item;
        }
        System.assertEquals(initial,new Map<Id,Case_to_Capacity_Mapping__c>(segments(item.Id)).keySet());
        System.runAs(actor()) {item.Estimated_Effort_Hours__c=14;update item;}
        System.assertEquals(6,segments(item.Id)[1].Planned_Hours__c);
        System.runAs(actor()) {item.Estimated_Effort_Hours__c=10;update item;}
        List<Case_to_Capacity_Mapping__c> work=segments(item.Id);
        System.assertEquals(2,work.size());System.assertEquals(8,work[0].Planned_Hours__c);
        System.assertEquals(2,work[1].Planned_Hours__c);
        System.assertEquals(false,[SELECT Needs_Replanning__c FROM Case WHERE Id=:item.Id].Needs_Replanning__c);
    }

    @IsTest static void triggerHistoryErrorRollsBackEstimate() {
        weekdays();
        Case item=assignFromQueue(engineers()[0].Id,11);
        Set<Id> original=new Map<Id,Case_to_Capacity_Mapping__c>(segments(item.Id)).keySet();
        System.runAs(actor()) {
            item.Estimated_Effort_Hours__c=6;
            Database.SaveResult result=Database.update(item,false);
            System.assertEquals(false,result.isSuccess());
            System.assert(result.getErrors()[0].getMessage().contains(System.Label.Case_Effort_Below_History));
        }
        System.assertEquals(11,[SELECT Estimated_Effort_Hours__c FROM Case WHERE Id=:item.Id].Estimated_Effort_Hours__c);
        System.assertEquals(original,new Map<Id,Case_to_Capacity_Mapping__c>(segments(item.Id)).keySet());
    }

    @IsTest static void triggerReopenWaitsForEffortChange() {
        Date today;
        System.runAs(actor()){today=Date.today();}
        CaseSchedulingService.assignmentDateOverride=today;
        CaseSchedulingService.workingDatesOverride=new Set<Date>{today,today.addDays(1),today.addDays(2)};
        Case item=assignFromQueue(engineers()[0].Id,11);
        System.runAs(actor()){item.Status='Closed';item.Closure_Reason__c='Junk';update item;}
        System.assertEquals(1,segments(item.Id).size());
        System.runAs(actor()){item.Status='New';update item;}
        Case reopened=[SELECT Scheduling_Status__c,Needs_Replanning__c FROM Case WHERE Id=:item.Id];
        System.assertEquals('Unscheduled',reopened.Scheduling_Status__c);
        System.assertEquals(true,reopened.Needs_Replanning__c);
        System.assertEquals(1,segments(item.Id).size());
        System.runAs(actor()){item.Estimated_Effort_Hours__c=12;update item;}
        System.assertEquals(12,[SELECT Total_Planned_Hours__c FROM Case WHERE Id=:item.Id].Total_Planned_Hours__c);
        System.runAs(actor()){
            item.Status='Closed';item.Closure_Reason__c='Junk';update item;
            item.Status='New';item.Estimated_Effort_Hours__c=14;update item;
        }
        Case saved=[SELECT Scheduling_Status__c,Needs_Replanning__c,Total_Planned_Hours__c FROM Case WHERE Id=:item.Id];
        System.assertEquals('Scheduled',saved.Scheduling_Status__c);
        System.assertEquals(false,saved.Needs_Replanning__c);
        System.assertEquals(14,saved.Total_Planned_Hours__c);
    }

    @IsTest static void triggerPartialPlanAndQueueReturn() {
        weekdays();
        Case item=assignFromQueue(engineers()[0].Id,600);
        System.assertEquals('Unplaceable',[SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
        Id history=segments(item.Id)[0].Id;
        System.runAs(actor()){item.Estimated_Effort_Hours__c=16;update item;}
        System.assertEquals('Scheduled',[SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
        System.assertEquals(16,[SELECT Total_Planned_Hours__c FROM Case WHERE Id=:item.Id].Total_Planned_Hours__c);
        reassign(item,intakeQueue());
        System.assertEquals(1,segments(item.Id).size());
        System.assertEquals(history,segments(item.Id)[0].Id);
        System.assertEquals('Unscheduled',[SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
    }

    @IsTest static void triggerOptOutAndAssignmentValidation() {
        User target=engineers()[0];target.Is_Scheduled__c=false;update target;
        System.runAs(new User(Id=UserInfo.getUserId())) {
            weekdays();
            Case item=assignFromQueue(target.Id,11);
            System.assertEquals(0,segments(item.Id).size());
            System.assertEquals('Unscheduled',[SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
            Case missing=makeCase(intakeQueue(),null);shareCases(new List<Case>{missing});
            System.runAs(actor()) {
                missing.OwnerId=target.Id;
                System.assertEquals(false,Database.update(missing,false).isSuccess());
            }
            System.assertEquals(intakeQueue(),[SELECT OwnerId FROM Case WHERE Id=:missing.Id].OwnerId);
            Case restricted=makeCase(intakeQueue(),6);
            User denied=[SELECT Id FROM User WHERE Alias='cap3deny' LIMIT 1];
            insert new CaseShare(CaseId=restricted.Id,UserOrGroupId=denied.Id,CaseAccessLevel='Edit',RowCause='Manual');
            System.runAs(denied) {
                restricted.OwnerId=target.Id;
                System.assertEquals(false,Database.update(restricted,false).isSuccess());
            }
            System.assertEquals(0,segments(restricted.Id).size());
        }
    }

    @IsTest static void triggerUserAndBillingEditsDoNotPlan() {
        weekdays();
        User engineer=engineers()[0];
        Case item=assignFromQueue(engineer.Id,11);
        Set<Id> original=new Map<Id,Case_to_Capacity_Mapping__c>(segments(item.Id)).keySet();
        System.runAs(new User(Id=UserInfo.getUserId())) {
            engineer.Daily_Working_Hours__c=6;engineer.Is_Scheduled__c=false;update engineer;
        }
        System.assertEquals(original,new Map<Id,Case_to_Capacity_Mapping__c>(segments(item.Id)).keySet());
        Case billing=new Case(Subject='Billing event exclusion',OwnerId=intakeQueue(),Status='New',Origin='Phone',Region__c='Benelux',
            RecordTypeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Billing').getRecordTypeId());
        insert billing;shareCases(new List<Case>{billing});
        System.runAs(actor()){billing.OwnerId=engineer.Id;billing.Estimated_Effort_Hours__c=9;update billing;}
        System.assertEquals(0,segments(billing.Id).size());
        Case neverScheduled=makeCase(engineer.Id,6);shareCases(new List<Case>{neverScheduled});
        System.runAs(actor()){neverScheduled.Estimated_Effort_Hours__c=7;update neverScheduled;}
        System.assertEquals(0,segments(neverScheduled.Id).size());
    }

    @IsTest static void triggerCombinedOwnerEffortAndBulk() {
        weekdays();List<User> users=engineers();Id queueId=intakeQueue();
        Id typeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Technical').getRecordTypeId();
        List<Case> items=new List<Case>();
        for(Integer i=0;i<200;i++)items.add(new Case(Subject='Trigger bulk '+i,OwnerId=queueId,Status='New',Origin='Phone',
            Region__c='Benelux',RecordTypeId=typeId,Estimated_Effort_Hours__c=6));
        insert items;shareCases(items);
        for(Integer i=0;i<items.size();i++){items[i].OwnerId=users[Math.mod(i,20)].Id;items[i].Estimated_Effort_Hours__c=11;}
        Test.startTest();
        System.runAs(actor()) {
            update items;
            System.assert(Limits.getQueries()<20);System.assert(Limits.getDmlStatements()<10);
        }
        Test.stopTest();
        Set<Id> ids=new Map<Id,Case>(items).keySet();
        for(Case saved:[SELECT Total_Planned_Hours__c,Scheduling_Status__c FROM Case WHERE Id IN :ids]) {
            System.assertEquals(11,saved.Total_Planned_Hours__c);System.assertEquals('Scheduled',saved.Scheduling_Status__c);
        }
        for(Capacity__c capacity:[SELECT Planned_Hours__c,Available_Hours__c FROM Capacity__c])System.assert(capacity.Planned_Hours__c<=capacity.Available_Hours__c);
    }

    @IsTest static void triggerMultipleChunksAndLaterUpdate() {
        weekdays();Id owner=engineers()[0].Id,queueId=intakeQueue();
        Id typeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Technical').getRecordTypeId();
        List<Case> items=new List<Case>();
        for(Integer i=0;i<201;i++)items.add(new Case(Subject='Chunk '+i,OwnerId=queueId,Status='New',Origin='Phone',
            Region__c='Benelux',RecordTypeId=typeId,Estimated_Effort_Hours__c=0.1));
        insert items;shareCases(items);
        for(Case item:items)item.OwnerId=owner;
        Test.startTest();
        System.runAs(actor()) {
            update items;
            items[0].Estimated_Effort_Hours__c=0.2;update items[0];
        }
        Test.stopTest();
        Set<Id> ids=new Map<Id,Case>(items).keySet();
        System.assertEquals(201,[SELECT count() FROM Case WHERE Id IN :ids AND Scheduling_Status__c='Scheduled']);
        System.assertEquals(0.2,[SELECT Total_Planned_Hours__c FROM Case WHERE Id=:items[0].Id].Total_Planned_Hours__c);
        for(Capacity__c capacity:[SELECT Planned_Hours__c,Available_Hours__c FROM Capacity__c])System.assert(capacity.Planned_Hours__c<=capacity.Available_Hours__c);
    }

    @IsTest static void reassignPreservesHistoryAndOtherCases() {
        weekdays();
        List<User> users=engineers();
        Case item=makeCase(users[0].Id,11);
        Case_to_Capacity_Mapping__c history=book(item,users[0].Id,MONDAY,8);
        Case_to_Capacity_Mapping__c obsolete=book(item,users[0].Id,MONDAY.addDays(1),3);
        Case other=makeCase(users[1].Id,8);
        other.Region__c='DACH';update other;
        Case_to_Capacity_Mapping__c hidden=book(other,users[1].Id,MONDAY,8);
        shareCases(new List<Case>{item});
        reassign(item,users[1].Id);
        System.runAs(actor()) { CaseSchedulingService.replanCases(new Set<Id>{item.Id}); }
        List<Case_to_Capacity_Mapping__c> work=segments(item.Id);
        System.assertEquals(2,work.size());
        System.assertEquals(history.Id,work[0].Id);
        System.assertEquals(8,work[0].Planned_Hours__c);
        System.assertEquals(users[0].Id,work[0].Capacity__r.Engineer__c);
        System.assertEquals(MONDAY.addDays(1),work[1].Work_Date__c);
        System.assertEquals(3,work[1].Planned_Hours__c);
        System.assertEquals(users[1].Id,work[1].Capacity__r.Engineer__c);
        System.assertEquals(0,[SELECT count() FROM Case_to_Capacity_Mapping__c WHERE Id=:obsolete.Id]);
        System.assertEquals(8,[SELECT Planned_Hours__c FROM Case_to_Capacity_Mapping__c WHERE Id=:hidden.Id].Planned_Hours__c);
        System.assertEquals(0,[SELECT Planned_Hours__c FROM Capacity__c WHERE Id=:obsolete.Capacity__c].Planned_Hours__c);
        assertDerivedValues(item.Id, actor());
    }

    @IsTest static void effortChangesAndRepeatedReplanning() {
        weekdays();
        Id engineer=engineers()[0].Id;
        Case item=makeCase(engineer,11);
        Case_to_Capacity_Mapping__c history=book(item,engineer,MONDAY,8);
        book(item,engineer,MONDAY.addDays(1),3);
        shareCases(new List<Case>{item});
        item.Estimated_Effort_Hours__c=10;
        System.runAs(actor()) {update item;CaseSchedulingService.replanCases(new Set<Id>{item.Id});}
        System.assertEquals(2,segments(item.Id)[1].Planned_Hours__c);
        item.Estimated_Effort_Hours__c=14;
        System.runAs(actor()) {
            update item;
            CaseSchedulingService.replanCases(new Set<Id>{item.Id});
            CaseSchedulingService.replanCases(new Set<Id>{item.Id});
            CaseSchedulingService.replanCases(null);
            CaseSchedulingService.replanCases(new Set<Id>());
        }
        List<Case_to_Capacity_Mapping__c> work=segments(item.Id);
        System.assertEquals(2,work.size());
        System.assertEquals(history.Id,work[0].Id);
        System.assertEquals(6,work[1].Planned_Hours__c);
        System.assertEquals(14,[SELECT Total_Planned_Hours__c FROM Case WHERE Id=:item.Id].Total_Planned_Hours__c);
        assertDerivedValues(item.Id, actor());
    }

    @IsTest static void belowHistoryRejectsWholeBatch() {
        weekdays();
        List<User> users=engineers();
        Case item=makeCase(users[0].Id,11);
        Case_to_Capacity_Mapping__c history=book(item,users[0].Id,MONDAY,8);
        Case_to_Capacity_Mapping__c future=book(item,users[0].Id,MONDAY.addDays(1),3);
        Case other=makeCase(users[1].Id,4);
        Case_to_Capacity_Mapping__c otherFuture=book(other,users[1].Id,MONDAY.addDays(1),4);
        shareCases(new List<Case>{item,other});
        item.Estimated_Effort_Hours__c=6;
        System.runAs(actor()) {
            update item;
            try {CaseSchedulingService.replanCases(new Set<Id>{item.Id,other.Id});System.assert(false);}
            catch(CaseSchedulingService.SchedulingException problem) {
                System.assertEquals(System.Label.Case_Effort_Below_History,problem.getMessage());
            }
        }
        Set<Id> expected=new Set<Id>{history.Id,future.Id,otherFuture.Id};
        System.assertEquals(3,[SELECT count() FROM Case_to_Capacity_Mapping__c WHERE Id IN :expected]);
        item.Estimated_Effort_Hours__c=8;
        System.runAs(actor()) {update item;CaseSchedulingService.replanCases(new Set<Id>{item.Id});}
        System.assertEquals(1,segments(item.Id).size());
        System.assertEquals(history.Id,segments(item.Id)[0].Id);
        System.assertEquals('Scheduled',[SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
    }

    @IsTest static void cleanupRollsBackAfterAllocationFailure() {
        weekdays();
        List<User> users=engineers();
        Case item=makeCase(users[0].Id,11);
        Case_to_Capacity_Mapping__c history=book(item,users[0].Id,MONDAY,8);
        Case_to_Capacity_Mapping__c future=book(item,users[0].Id,MONDAY.addDays(1),3);
        insert new Capacity__c(Engineer__c=users[2].Id,Capacity_Date__c=MONDAY,Available_Hours__c=8,
            Unique_Key__c=String.valueOf(users[1].Id)+'_'+String.valueOf(MONDAY));
        shareCases(new List<Case>{item});
        System.runAs(actor()) {
            item.OwnerId=users[1].Id;
            Database.SaveResult result=Database.update(item,false);
            System.assertEquals(false,result.isSuccess());
            System.assert(result.getErrors()[0].getMessage().contains(System.Label.Case_Scheduling_Error));
        }
        System.assertEquals(users[0].Id,[SELECT OwnerId FROM Case WHERE Id=:item.Id].OwnerId);
        List<Case_to_Capacity_Mapping__c> work=segments(item.Id);
        System.assertEquals(2,work.size());System.assertEquals(history.Id,work[0].Id);
        System.assertEquals(future.Id,work[1].Id);
        System.assertEquals(3,[SELECT Planned_Hours__c FROM Capacity__c WHERE Id=:future.Capacity__c].Planned_Hours__c);
    }

    @IsTest static void deletionPermissionIsRequired() {
        weekdays();
        Case item=makeCase(engineers()[0].Id,3);
        Case_to_Capacity_Mapping__c future=book(item,item.OwnerId,MONDAY.addDays(1),3);
        User denied=[SELECT Id FROM User WHERE Alias='cap3deny' LIMIT 1];
        insert new CaseShare(CaseId=item.Id,UserOrGroupId=denied.Id,CaseAccessLevel='Edit',RowCause='Manual');
        System.runAs(denied) {
            System.assert(Case_to_Capacity_Mapping__c.SObjectType.getDescribe().isCreateable());
            System.assert(!Case_to_Capacity_Mapping__c.SObjectType.getDescribe().isDeletable());
            try {CaseSchedulingService.replanCases(new Set<Id>{item.Id});System.assert(false);}
            catch(CaseSchedulingService.SchedulingException problem) {
                System.assertEquals(System.Label.Case_Scheduling_Error,problem.getMessage());
            }
        }
        System.assertEquals(future.Id,segments(item.Id)[0].Id);
    }

    @IsTest static void closurePreservesHistoryAndReopenDoesNotPlan() {
        Date today;
        System.runAs(actor()) { today=Date.today(); }
        Id engineer=engineers()[0].Id;
        Case item=makeCase(engineer,11);
        Case_to_Capacity_Mapping__c past=book(item,engineer,today.addDays(-1),2);
        Case_to_Capacity_Mapping__c current=book(item,engineer,today,6);
        Case_to_Capacity_Mapping__c future=book(item,engineer,today.addDays(1),3);
        Case other=makeCase(engineer,4);
        Case_to_Capacity_Mapping__c otherFuture=book(other,engineer,today.addDays(1),4);
        shareCases(new List<Case>{item});
        item.Status='Closed';item.Closure_Reason__c='Junk';
        System.runAs(actor()){update item;}
        Case closedValues = assertDerivedValues(item.Id, actor());
        System.assertEquals(today.addDays(-1), closedValues.Planned_Start_Date__c);
        System.assertEquals(today, closedValues.Planned_Finish_Date__c);
        System.assertEquals(8, closedValues.Total_Planned_Hours__c);
        System.assertEquals(0,[SELECT count() FROM Case_to_Capacity_Mapping__c WHERE Id=:future.Id]);
        Set<Id> kept=new Set<Id>{past.Id,current.Id,otherFuture.Id};
        System.assertEquals(3,[SELECT count() FROM Case_to_Capacity_Mapping__c WHERE Id IN :kept]);
        item.Status='New';
        System.runAs(actor()){update item;}
        Case saved=[SELECT Needs_Replanning__c,Scheduling_Status__c FROM Case WHERE Id=:item.Id];
        System.assertEquals(true,saved.Needs_Replanning__c);
        System.assertEquals('Unscheduled',saved.Scheduling_Status__c);
        System.assertEquals(2,segments(item.Id).size());
    }

    @IsTest static void optedOutReplanningPreservesOldHistory() {
        List<User> users=engineers();
        users[1].Is_Scheduled__c=false;update users[1];
        System.runAs(new User(Id=UserInfo.getUserId())) {
            weekdays();
            Case item=makeCase(users[1].Id,11);
            Case_to_Capacity_Mapping__c history=book(item,users[0].Id,MONDAY,8);
            book(item,users[0].Id,MONDAY.addDays(1),3);
            shareCases(new List<Case>{item});
            System.runAs(actor()){CaseSchedulingService.replanCases(new Set<Id>{item.Id});}
            System.assertEquals(1,segments(item.Id).size());
            System.assertEquals(history.Id,segments(item.Id)[0].Id);
            System.assertEquals('Unscheduled',[SELECT Scheduling_Status__c FROM Case WHERE Id=:item.Id].Scheduling_Status__c);
        }
    }

    @IsTest static void replanQueueClosedAndBillingExclusions() {
        weekdays();
        Id engineer=engineers()[0].Id;
        Id queueId=[SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='Benelux_Technical' LIMIT 1].Id;
        Case queued=makeCase(queueId,5);
        Case_to_Capacity_Mapping__c queueHistory=book(queued,engineer,MONDAY,2);
        book(queued,engineer,MONDAY.addDays(1),3);
        queued.Scheduling_Status__c='Scheduled';queued.Needs_Replanning__c=true;update queued;
        Case closed=new Case(Subject='Closed replan exclusion',OwnerId=engineer,Status='Closed',Origin='Phone',
            Closure_Reason__c='Junk',Estimated_Effort_Hours__c=1,
            RecordTypeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Technical').getRecordTypeId());
        Case billing=new Case(Subject='Billing replan exclusion',OwnerId=engineer,Status='New',Origin='Phone',
            Scheduling_Status__c='Scheduled',
            RecordTypeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Billing').getRecordTypeId());
        insert new List<Case>{closed,billing};
        Case_to_Capacity_Mapping__c closedHistory=book(closed,engineer,MONDAY,2);
        book(closed,engineer,MONDAY.addDays(1),3);
        shareCases(new List<Case>{queued,closed,billing});
        System.runAs(actor()) {CaseSchedulingService.replanCases(new Set<Id>{queued.Id,closed.Id,billing.Id});}
        System.assertEquals(1,segments(queued.Id).size());
        System.assertEquals(queueHistory.Id,segments(queued.Id)[0].Id);
        System.assertEquals(1,segments(closed.Id).size());
        System.assertEquals(closedHistory.Id,segments(closed.Id)[0].Id);
        System.assertEquals(0,segments(billing.Id).size());
        Case saved=[SELECT Scheduling_Status__c,Needs_Replanning__c FROM Case WHERE Id=:queued.Id];
        System.assertEquals('Unscheduled',saved.Scheduling_Status__c);
        System.assertEquals(false,saved.Needs_Replanning__c);
        System.assertEquals('Scheduled',[SELECT Scheduling_Status__c FROM Case WHERE Id=:billing.Id].Scheduling_Status__c);
    }

    @IsTest static void bulkReplanningSharesFreedCapacity() {
        weekdays();
        List<User> users=engineers();
        Id typeId=Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Technical').getRecordTypeId();
        List<Case> items=new List<Case>();List<Capacity__c> capacity=new List<Capacity__c>();
        for(User engineer:users) {
            capacity.add(new Capacity__c(Engineer__c=engineer.Id,Capacity_Date__c=MONDAY,Available_Hours__c=8));
            capacity.add(new Capacity__c(Engineer__c=engineer.Id,Capacity_Date__c=MONDAY.addDays(1),Available_Hours__c=8));
        }
        for(Integer i=0;i<200;i++)items.add(new Case(Subject='Bulk replan '+i,OwnerId=users[Math.mod(i,20)].Id,
            Status='New',Origin='Phone',Region__c='Benelux',RecordTypeId=typeId,Estimated_Effort_Hours__c=3));
        insert items;insert capacity;
        List<Case_to_Capacity_Mapping__c> old=new List<Case_to_Capacity_Mapping__c>();
        for(Integer i=0;i<items.size();i++) {
            Integer engineerIndex=Math.mod(i,20);
            old.add(new Case_to_Capacity_Mapping__c(Case__c=items[i].Id,Capacity__c=capacity[2*engineerIndex].Id,
                Work_Date__c=MONDAY,Planned_Hours__c=0.5));
            old.add(new Case_to_Capacity_Mapping__c(Case__c=items[i].Id,Capacity__c=capacity[2*engineerIndex+1].Id,
                Work_Date__c=MONDAY.addDays(1),Planned_Hours__c=0.5));
        }
        insert old;shareCases(items);
        Set<Id> historyIds=new Set<Id>(),futureIds=new Set<Id>();
        for(Case_to_Capacity_Mapping__c block:old){if(block.Work_Date__c==MONDAY)historyIds.add(block.Id);else futureIds.add(block.Id);}
        Set<Id> ids=new Map<Id,Case>(items).keySet();
        Test.startTest();
        System.runAs(actor()) {
            CaseSchedulingService.replanCases(ids);
            System.assert(Limits.getQueries()<20);System.assert(Limits.getDmlStatements()<10);
        }
        Test.stopTest();
        System.assertEquals(200,[SELECT count() FROM Case_to_Capacity_Mapping__c WHERE Id IN :historyIds]);
        System.assertEquals(0,[SELECT count() FROM Case_to_Capacity_Mapping__c WHERE Id IN :futureIds]);
        for(Case item:[SELECT Total_Planned_Hours__c,Scheduling_Status__c FROM Case WHERE Id IN :ids]){
            System.assertEquals(3,item.Total_Planned_Hours__c);System.assertEquals('Scheduled',item.Scheduling_Status__c);
        }
        for(Capacity__c day:[SELECT Planned_Hours__c,Available_Hours__c FROM Capacity__c])System.assert(day.Planned_Hours__c<=day.Available_Hours__c);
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
        assertDerivedValues(item.Id, actor());
        assertDerivedValues(item.Id, engineers()[0]);
    }

    @IsTest static void derivedValuesMoveWithEstimate() {
        weekdays();
        Case item = assignFromQueue(engineers()[0].Id, 11);
        System.assertEquals(MONDAY.addDays(1), assertDerivedValues(item.Id, actor()).Planned_Finish_Date__c);
        item.Estimated_Effort_Hours__c = 25;
        System.runAs(actor()) { update item; }
        Case extended = assertDerivedValues(item.Id, actor());
        System.assertEquals(MONDAY.addDays(3), extended.Planned_Finish_Date__c);
        System.assertEquals(25, extended.Total_Planned_Hours__c);
        item.Estimated_Effort_Hours__c = 8;
        System.runAs(actor()) { update item; }
        Case shortened = assertDerivedValues(item.Id, engineers()[0]);
        System.assertEquals(MONDAY, shortened.Planned_Start_Date__c);
        System.assertEquals(MONDAY, shortened.Planned_Finish_Date__c);
        System.assertEquals(8, shortened.Total_Planned_Hours__c);
    }

    @IsTest static void derivedValuesEmptyAndFullCleanup() {
        Case item = makeCase(engineers()[0].Id, 8);
        shareCases(new List<Case>{item});
        Case empty = assertDerivedValues(item.Id, actor());
        System.assertEquals('Unscheduled', empty.Scheduling_Status__c);
        System.assertEquals(0, empty.Total_Planned_Hours__c);
        System.assertEquals(null, empty.Planned_Start_Date__c);
        System.assertEquals(null, empty.Planned_Finish_Date__c);
        Date today;
        System.runAs(actor()) { today = Date.today(); }
        book(item, item.OwnerId, today.addDays(1), 8);
        System.assertEquals(8, assertDerivedValues(item.Id, actor()).Total_Planned_Hours__c);
        item.Status = 'Closed';
        item.Closure_Reason__c = 'Junk';
        System.runAs(actor()) { update item; }
        Case cleaned = assertDerivedValues(item.Id, engineers()[0]);
        System.assertEquals(0, cleaned.Total_Planned_Hours__c);
        System.assertEquals(null, cleaned.Planned_Start_Date__c);
        System.assertEquals(null, cleaned.Planned_Finish_Date__c);
        System.assertEquals(8, cleaned.Outstanding_Effort_Hours__c);
    }

    @IsTest static void hiddenBookingAndLegacyCapacity() {
        weekdays();
        Id engineer = engineers()[0].Id;
        Case other = makeCase(engineer, 5);
        other.Region__c='DACH';update other;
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
        Case partial = assertDerivedValues(item.Id, actor());
        System.assert(partial.Total_Planned_Hours__c > 0 && partial.Total_Planned_Hours__c < 600);
        System.assert(partial.Outstanding_Effort_Hours__c > 0);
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
        Case emptyPlan = assertDerivedValues(impossible.Id, actor());
        System.assertEquals(0, emptyPlan.Total_Planned_Hours__c);
        System.assertEquals(null, emptyPlan.Planned_Start_Date__c);
        System.assertEquals(null, emptyPlan.Planned_Finish_Date__c);
        System.assertEquals(8, emptyPlan.Outstanding_Effort_Hours__c);
    }

    @IsTest static void deniedAndDuplicateInputs() {
        weekdays();
        Id engineer = engineers()[0].Id;
        Case item = makeCase(engineer, 11);
        item.Region__c='DACH';update item;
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