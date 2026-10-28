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
                for (Date workDate : workingDates) {
                    if (outstanding == 0) {
                        break;
                    }
                    String key = dayKey(item.OwnerId, workDate);
                    Decimal available = remainingByDay.containsKey(key)
                        ? remainingByDay.get(key) : engineers.get(item.OwnerId).Daily_Working_Hours__c;
                    Decimal hours = Math.min(available, outstanding);
                    if (hours <= 0) {
                        continue;
                    }
                    if (!capacityByDay.containsKey(key) && !newCapacityByDay.containsKey(key)) {
                        newCapacityByDay.put(key, new Capacity__c(Engineer__c = item.OwnerId,
                            Capacity_Date__c = workDate,
                            Available_Hours__c = engineers.get(item.OwnerId).Daily_Working_Hours__c,
                            Unique_Key__c = key));
                    }
                    segments.add(new Case_to_Capacity_Mapping__c(Case__c = item.Id,
                        Work_Date__c = workDate, Planned_Hours__c = hours));
                    segmentKeys.add(key);
                    remainingByDay.put(key, available - hours);
                    outstanding -= hours;
                }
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