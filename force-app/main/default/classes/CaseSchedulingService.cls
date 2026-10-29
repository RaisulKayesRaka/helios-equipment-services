public with sharing class CaseSchedulingService {
    public class SchedulingException extends Exception {}

    @TestVisible private static Date assignmentDateOverride;
    @TestVisible private static Set<Date> workingDatesOverride;

    public static void handleCaseUpdates(List<Case> currentCases, Map<Id, Case> priorById) {
        if (currentCases == null || currentCases.isEmpty() || priorById == null) {
            return;
        }
        Set<Id> affected = new Set<Id>();
        try {
            Id technicalId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName()
                .get('Technical').getRecordTypeId();
            for (Case item : currentCases) {
                Case prior = priorById.get(item.Id);
                if (prior == null || item.IsClosed || item.RecordTypeId != technicalId) {
                    continue;
                }
                Boolean ownerChanged = item.OwnerId != prior.OwnerId;
                Boolean userOwned = item.OwnerId.getSObjectType() == User.SObjectType;
                Boolean userAssignment = ownerChanged && userOwned;
                Boolean queueReturn = ownerChanged && !userOwned
                    && prior.OwnerId.getSObjectType() == User.SObjectType;
                Boolean priorPlan = prior.Scheduling_Status__c == 'Scheduled'
                    || (prior.Scheduling_Status__c == 'Unplaceable'
                        && prior.Total_Planned_Hours__c != null && prior.Total_Planned_Hours__c > 0)
                    || prior.Needs_Replanning__c || prior.IsClosed;
                Boolean effortChange = userOwned && priorPlan
                    && item.Estimated_Effort_Hours__c != prior.Estimated_Effort_Hours__c;
                if (userAssignment || queueReturn || effortChange) {
                    affected.add(item.Id);
                }
            }
            if (!affected.isEmpty()) {
                replanCases(affected);
            }
        } catch (Exception problem) {
            String message = problem instanceof SchedulingException
                ? problem.getMessage() : System.Label.Case_Scheduling_Error;
            for (Case item : currentCases) {
                if (affected.isEmpty() || affected.contains(item.Id)) {
                    item.addError(message);
                }
            }
        }
    }

    public static void planCases(Set<Id> caseIds) {
        schedule(caseIds, false);
    }

    public static void replanCases(Set<Id> caseIds) {
        schedule(caseIds, true);
    }

    @InvocableMethod(label='Roll Forward Overdue Work')
    public static void rollForward(List<Id> caseIds) {
        if (caseIds == null || caseIds.isEmpty()) return;
        Savepoint checkpoint;
        try {
            Date today = assignmentDateOverride == null ? Date.today() : assignmentDateOverride;
            Date lastDate = today.addDays(59);
            List<Case_to_Capacity_Mapping__c> overdue = [
                SELECT Id, Case__c, Capacity__r.Engineer__c, Work_Date__c, Planned_Hours__c,
                       Case__r.Total_Planned_Hours__c, Case__r.Estimated_Effort_Hours__c
                FROM Case_to_Capacity_Mapping__c
                WHERE Case__c IN :caseIds AND Case__r.IsClosed = false
                    AND Completed__c = false AND Work_Date__c < :today
                WITH USER_MODE FOR UPDATE
            ];
            if (overdue.isEmpty()) return;
            requireWrites();
            if (!Case_to_Capacity_Mapping__c.SObjectType.getDescribe().isUpdateable()
                || !Case_to_Capacity_Mapping__c.SObjectType.getDescribe().isDeletable()) fail();
            Set<Id> engineerIds = new Set<Id>();
            for (Case_to_Capacity_Mapping__c block : overdue) engineerIds.add(block.Capacity__r.Engineer__c);
            Map<Id, User> engineers = new Map<Id, User>([
                SELECT Id, IsActive, Is_Scheduled__c, Daily_Working_Hours__c
                FROM User WHERE Id IN :engineerIds WITH USER_MODE
            ]);
            Map<String, Capacity__c> capacities = new Map<String, Capacity__c>();
            Map<String, Decimal> balances = new Map<String, Decimal>();
            for (Capacity__c capacity : [
                SELECT Id, Engineer__c, Capacity_Date__c, Available_Hours__c, Planned_Hours__c
                FROM Capacity__c WHERE Engineer__c IN :engineerIds
                    AND Capacity_Date__c >= :today AND Capacity_Date__c <= :lastDate
                WITH USER_MODE FOR UPDATE
            ]) {
                String key = dayKey(capacity.Engineer__c, capacity.Capacity_Date__c);
                if (capacities.containsKey(key) || capacity.Available_Hours__c == null
                    || capacity.Available_Hours__c < 0 || capacity.Available_Hours__c > 24) fail();
                capacities.put(key, capacity);
                balances.put(key, Math.max(capacity.Available_Hours__c - capacity.Planned_Hours__c, 0));
            }
            List<Date> dates = getWorkingDates(today);
            Map<String, Capacity__c> newCapacities = new Map<String, Capacity__c>();
            List<Case_to_Capacity_Mapping__c> placed = new List<Case_to_Capacity_Mapping__c>();
            List<String> keys = new List<String>();
            List<Case_to_Capacity_Mapping__c> removed = new List<Case_to_Capacity_Mapping__c>();
            List<Case_to_Capacity_Mapping__c> retained = new List<Case_to_Capacity_Mapping__c>();
            Map<Id, Case> cases = new Map<Id, Case>();
            for (Case_to_Capacity_Mapping__c block : overdue) {
                User engineer = engineers.get(block.Capacity__r.Engineer__c);
                if (engineer == null) fail();
                Case outcome = cases.get(block.Case__c);
                if (outcome == null) {
                    outcome = new Case(Id=block.Case__c, Needs_Replanning__c=true, Scheduling_Status__c=
                        block.Case__r.Total_Planned_Hours__c == block.Case__r.Estimated_Effort_Hours__c
                            ? 'Scheduled' : 'Unplaceable');
                    cases.put(block.Case__c, outcome);
                }
                if (!engineer.Is_Scheduled__c || !engineer.IsActive) {
                    outcome.Scheduling_Status__c = 'Unscheduled';
                    continue;
                }
                if (engineer.Daily_Working_Hours__c == null || engineer.Daily_Working_Hours__c <= 0
                    || engineer.Daily_Working_Hours__c > 24) fail();
                Decimal remainder = allocate(block.Case__c, engineer, block.Planned_Hours__c,
                    dates, capacities, balances, newCapacities, placed, keys);
                if (remainder == 0) removed.add(new Case_to_Capacity_Mapping__c(Id=block.Id));
                else {
                    retained.add(new Case_to_Capacity_Mapping__c(Id=block.Id, Planned_Hours__c=remainder));
                    if (outcome.Scheduling_Status__c != 'Unscheduled') outcome.Scheduling_Status__c='Unplaceable';
                }
            }
            checkpoint = Database.setSavepoint();
            List<Capacity__c> created = newCapacities.values();
            if (!created.isEmpty()) insert as user created;
            capacities.putAll(newCapacities);
            for (Integer i=0; i<placed.size(); i++) placed[i].Capacity__c=capacities.get(keys[i]).Id;
            if (!removed.isEmpty()) delete as user removed;
            if (!retained.isEmpty()) update as user retained;
            if (!placed.isEmpty()) insert as user placed;
            List<Case> updates = cases.values();
            update as user updates;
        } catch (Exception problem) {
            if (checkpoint != null) Database.rollback(checkpoint);
            throw new SchedulingException(System.Label.Case_Nightly_Maintenance_Error);
        }
    }

    private static Decimal allocate(Id caseId, User engineer, Decimal outstanding, List<Date> dates,
        Map<String, Capacity__c> capacities, Map<String, Decimal> balances,
        Map<String, Capacity__c> created, List<Case_to_Capacity_Mapping__c> segments, List<String> keys) {
        for (Date day : dates) {
            if (outstanding == 0) break;
            String key = dayKey(engineer.Id, day);
            Decimal available = balances.containsKey(key) ? balances.get(key) : engineer.Daily_Working_Hours__c;
            Decimal hours = Math.min(available, outstanding);
            if (hours <= 0) continue;
            if (!capacities.containsKey(key) && !created.containsKey(key)) {
                created.put(key, new Capacity__c(Engineer__c=engineer.Id, Capacity_Date__c=day,
                    Available_Hours__c=engineer.Daily_Working_Hours__c, Unique_Key__c=key));
            }
            segments.add(new Case_to_Capacity_Mapping__c(Case__c=caseId, Work_Date__c=day, Planned_Hours__c=hours));
            keys.add(key);
            balances.put(key, available-hours);
            outstanding -= hours;
        }
        return outstanding;
    }

    private static void schedule(Set<Id> caseIds, Boolean rebuild) {
        if (caseIds == null || caseIds.isEmpty()) {
            return;
        }
        Savepoint checkpoint;
        try {
            Date firstDate = assignmentDateOverride == null ? Date.today() : assignmentDateOverride;
            Date lastDate = firstDate.addDays(59);
            List<Case> requested = [
                SELECT Id, OwnerId, IsClosed, RecordType.DeveloperName,
                       Estimated_Effort_Hours__c, Total_Planned_Hours__c
                FROM Case WHERE Id IN :caseIds WITH USER_MODE ORDER BY Id
            ];
            if (requested.size() != caseIds.size()) {
                fail();
            }
            requireWrites();
            if (rebuild) {
                if (!Case_to_Capacity_Mapping__c.SObjectType.getDescribe().isDeletable()) {
                    fail();
                }
                Set<Id> technicalIds = new Set<Id>();
                for (Case item : requested) {
                    if (item.RecordType.DeveloperName == 'Technical') {
                        technicalIds.add(item.Id);
                    }
                }
                Map<Id, Decimal> historicalHours = new Map<Id, Decimal>();
                List<Case_to_Capacity_Mapping__c> futureWork = new List<Case_to_Capacity_Mapping__c>();
                List<Case_to_Capacity_Mapping__c> oldWork = [
                    SELECT Id, Case__c, Work_Date__c, Planned_Hours__c
                    FROM Case_to_Capacity_Mapping__c WHERE Case__c IN :technicalIds WITH USER_MODE
                ];
                for (Case_to_Capacity_Mapping__c block : oldWork) {
                    if (block.Work_Date__c > firstDate) {
                        futureWork.add(block);
                    } else {
                        Decimal previous = historicalHours.containsKey(block.Case__c)
                            ? historicalHours.get(block.Case__c) : 0;
                        historicalHours.put(block.Case__c, previous + block.Planned_Hours__c);
                    }
                }
                for (Case item : requested) {
                    if (!item.IsClosed && item.Estimated_Effort_Hours__c != null
                        && historicalHours.containsKey(item.Id)
                        && item.Estimated_Effort_Hours__c < historicalHours.get(item.Id)) {
                        throw new SchedulingException(System.Label.Case_Effort_Below_History);
                    }
                }
                if (!futureWork.isEmpty()) {
                    checkpoint = Database.setSavepoint();
                    delete as user futureWork;
                    requested = [
                        SELECT Id, OwnerId, IsClosed, RecordType.DeveloperName,
                               Estimated_Effort_Hours__c, Total_Planned_Hours__c
                        FROM Case WHERE Id IN :caseIds WITH USER_MODE ORDER BY Id
                    ];
                }
            }
            List<Case> candidates = new List<Case>();
            Set<Id> engineerIds = new Set<Id>();
            List<Case> updates = new List<Case>();
            for (Case item : requested) {
                if (!item.IsClosed && item.RecordType.DeveloperName == 'Technical'
                    && item.OwnerId.getSObjectType() == User.SObjectType) {
                    candidates.add(item);
                    engineerIds.add(item.OwnerId);
                } else if (rebuild && !item.IsClosed && item.RecordType.DeveloperName == 'Technical') {
                    updates.add(new Case(Id = item.Id, Scheduling_Status__c = 'Unscheduled',
                                         Needs_Replanning__c = false));
                }
            }
            if (candidates.isEmpty()) {
                if (!updates.isEmpty()) {
                    if (checkpoint == null) {
                        checkpoint = Database.setSavepoint();
                    }
                    update as user updates;
                }
                return;
            }
            Map<Id, User> engineers = new Map<Id, User>([
                SELECT Id, IsActive, Daily_Working_Hours__c, Is_Scheduled__c
                FROM User WHERE Id IN :engineerIds WITH USER_MODE
            ]);
            Set<Id> scheduledIds = new Set<Id>();
            for (Case item : candidates) {
                User engineer = engineers.get(item.OwnerId);
                if (engineer == null) {
                    fail();
                }
                if (!engineer.Is_Scheduled__c) {
                    updates.add(new Case(Id = item.Id, Scheduling_Status__c = 'Unscheduled',
                                         Needs_Replanning__c = false));
                } else {
                    if (!engineer.IsActive || engineer.Daily_Working_Hours__c == null
                        || engineer.Daily_Working_Hours__c <= 0 || engineer.Daily_Working_Hours__c > 24
                        || item.Estimated_Effort_Hours__c == null || item.Estimated_Effort_Hours__c <= 0) {
                        fail();
                    }
                    scheduledIds.add(engineer.Id);
                }
            }
            List<Date> workingDates = scheduledIds.isEmpty()
                ? new List<Date>() : getWorkingDates(firstDate);
            Map<String, Capacity__c> capacityByDay = new Map<String, Capacity__c>();
            Map<String, Decimal> remainingByDay = new Map<String, Decimal>();
            List<Capacity__c> existing = [
                SELECT Id, Engineer__c, Capacity_Date__c, Available_Hours__c, Planned_Hours__c
                FROM Capacity__c WHERE Engineer__c IN :scheduledIds
                    AND Capacity_Date__c >= :firstDate AND Capacity_Date__c <= :lastDate
                WITH USER_MODE FOR UPDATE
            ];
            for (Capacity__c capacity : existing) {
                String key = dayKey(capacity.Engineer__c, capacity.Capacity_Date__c);
                if (capacityByDay.containsKey(key) || capacity.Available_Hours__c == null
                    || capacity.Available_Hours__c < 0 || capacity.Available_Hours__c > 24) {
                    fail();
                }
                capacityByDay.put(key, capacity);
                remainingByDay.put(key, Math.max(capacity.Available_Hours__c
                    - (capacity.Planned_Hours__c == null ? 0 : capacity.Planned_Hours__c), 0));
            }
            Map<String, Capacity__c> newCapacityByDay = new Map<String, Capacity__c>();
            List<Case_to_Capacity_Mapping__c> segments = new List<Case_to_Capacity_Mapping__c>();
            List<String> segmentKeys = new List<String>();
            for (Case item : candidates) {
                if (!scheduledIds.contains(item.OwnerId)) {
                    continue;
                }
                Decimal outstanding = Math.max(item.Estimated_Effort_Hours__c
                    - (item.Total_Planned_Hours__c == null ? 0 : item.Total_Planned_Hours__c), 0);
                outstanding = allocate(item.Id, engineers.get(item.OwnerId), outstanding,
                    workingDates, capacityByDay, remainingByDay, newCapacityByDay, segments, segmentKeys);
                updates.add(new Case(Id = item.Id,
                    Scheduling_Status__c = outstanding == 0 ? 'Scheduled' : 'Unplaceable',
                    Needs_Replanning__c = false));
            }
            if (checkpoint == null) {
                checkpoint = Database.setSavepoint();
            }
            List<Capacity__c> newCapacity = newCapacityByDay.values();
            if (!newCapacity.isEmpty()) {
                insert as user newCapacity;
            }
            capacityByDay.putAll(newCapacityByDay);
            for (Integer i = 0; i < segments.size(); i++) {
                segments[i].Capacity__c = capacityByDay.get(segmentKeys[i]).Id;
            }
            if (!segments.isEmpty()) {
                insert as user segments;
            }
            if (!updates.isEmpty()) {
                update as user updates;
            }
        } catch (Exception problem) {
            if (checkpoint != null) {
                Database.rollback(checkpoint);
            }
            throw new SchedulingException(problem instanceof SchedulingException
                ? problem.getMessage() : System.Label.Case_Scheduling_Error);
        }
    }

    private static List<Date> getWorkingDates(Date firstDate) {
        List<Date> result = new List<Date>();
        if (Test.isRunningTest() && workingDatesOverride != null) {
            for (Integer offset = 0; offset < 60; offset++) {
                Date day = firstDate.addDays(offset);
                if (workingDatesOverride.contains(day)) {
                    result.add(day);
                }
            }
            return result;
        }
        List<BusinessHours> calendars = [
            SELECT Id, TimeZoneSidKey FROM BusinessHours
            WHERE IsActive = true AND IsDefault = true WITH USER_MODE
        ];
        if (calendars.size() != 1) {
            fail();
        }
        BusinessHours calendar = calendars[0];
        TimeZone zone = TimeZone.getTimeZone(calendar.TimeZoneSidKey);
        for (Integer offset = 0; offset < 60; offset++) {
            Date day = firstDate.addDays(offset);
            if (BusinessHours.diff(calendar.Id, localMidnight(day, zone),
                                   localMidnight(day.addDays(1), zone)) > 0) {
                result.add(day);
            }
        }
        return result;
    }

    @TestVisible private static Datetime localMidnight(Date day, TimeZone zone) {
        Datetime wallClock = Datetime.newInstanceGmt(day, Time.newInstance(0, 0, 0, 0));
        Datetime instant = wallClock.addSeconds(-zone.getOffset(wallClock) / 1000);
        return wallClock.addSeconds(-zone.getOffset(instant) / 1000);
    }

    private static String dayKey(Id engineerId, Date day) {
        return String.valueOf(engineerId) + '_' + String.valueOf(day);
    }

    private static void requireWrites() {
        if (!Case.SObjectType.getDescribe().isUpdateable()
            || !Case.Scheduling_Status__c.getDescribe().isUpdateable()
            || !Case.Needs_Replanning__c.getDescribe().isUpdateable()
            || !Capacity__c.SObjectType.getDescribe().isCreateable()
            || !Case_to_Capacity_Mapping__c.SObjectType.getDescribe().isCreateable()) {
            fail();
        }
        // User-mode queries/DML enforce every read/written field and record access.
    }

    private static void fail() {
        throw new SchedulingException(System.Label.Case_Scheduling_Error);
    }
}