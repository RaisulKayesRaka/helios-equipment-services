public with sharing class EquipmentCoverageAction {
    public class Request {
        @InvocableVariable(label='Serial Number' description='Exact equipment serial number supplied by the user. Ask for it when missing; never guess a serial number.' required=true)
        public String serialNumber;
    }

    public class Result {
        @InvocableVariable(label='Coverage Available' description='True only when coverage was determined from records the running user can access. When false, do not infer whether equipment or a plan exists.')
        public Boolean coverageAvailable;
        @InvocableVariable(label='Coverage Position' description='Covered, Expired, or Not Covered. Null when coverage cannot be disclosed or confirmed.')
        public String coveragePosition;
        @InvocableVariable(label='Coverage End Date' description='End date of the accessible linked coverage plan. Null when there is no plan or coverage cannot be disclosed.')
        public Date coverageEndDate;
        @InvocableVariable(label='Message' description='Safe explanation or request for a missing serial number. Do not replace an unavailable result with a guessed coverage position.')
        public String message;
    }

    @InvocableMethod(label='Get Equipment Coverage' description='Use for questions asking whether equipment is covered, its coverage position, or its coverage end date, identified by an exact serial number. Returns current Covered, Expired, or Not Covered status and end date using accessible equipment, account and linked plan records. Read-only; does not renew coverage or answer general knowledge questions.')
    public static List<Result> getCoverage(List<Request> requests) {
        List<Result> results = new List<Result>();
        if (requests == null) return results;
        Set<String> serials = new Set<String>();
        for (Request request : requests) {
            Result result = new Result();
            result.coverageAvailable = false;
            result.message = request == null || String.isBlank(request.serialNumber)
                ? Label.AI_Coverage_Serial_Required : Label.AI_Coverage_Unavailable;
            results.add(result);
            if (request != null && !String.isBlank(request.serialNumber)
                    && request.serialNumber.trim().length() <= 80) {
                serials.add(request.serialNumber.trim());
            }
        }
        if (serials.isEmpty()) return results;

        Map<String, Equipment__c> equipmentBySerial = new Map<String, Equipment__c>();
        Map<Id, Coverage_Plan__c> plansById = new Map<Id, Coverage_Plan__c>();
        Set<Id> accessibleAccountIds = new Set<Id>();
        try {
            List<Equipment__c> equipment = [
                SELECT Id, Serial_Number__c, Account__c, Current_Coverage_Plan__c
                FROM Equipment__c WHERE Serial_Number__c IN :serials WITH USER_MODE
            ];
            Set<Id> planIds = new Set<Id>();
            Set<Id> accountIds = new Set<Id>();
            for (Equipment__c unit : equipment) {
                equipmentBySerial.put(unit.Serial_Number__c.toUpperCase(), unit);
                accountIds.add(unit.Account__c);
                if (unit.Current_Coverage_Plan__c != null) planIds.add(unit.Current_Coverage_Plan__c);
            }
            if (!planIds.isEmpty()) {
                plansById = new Map<Id, Coverage_Plan__c>([
                    SELECT Id, Account__c, Status__c, Start_Date__c, End_Date__c
                    FROM Coverage_Plan__c WHERE Id IN :planIds WITH USER_MODE
                ]);
                for (Coverage_Plan__c plan : plansById.values()) accountIds.add(plan.Account__c);
            }
            if (!accountIds.isEmpty()) {
                accessibleAccountIds = new Map<Id, Account>([
                    SELECT Id FROM Account WHERE Id IN :accountIds WITH USER_MODE
                ]).keySet();
            }
        } catch (QueryException e) {
            // Fail closed: neither access errors nor raw platform messages reach the agent.
            System.debug(LoggingLevel.WARN, 'Equipment coverage lookup could not access the required records or fields.');
            return results;
        }

        Date today = Date.today();
        for (Integer i = 0; i < requests.size(); i++) {
            Request request = requests[i];
            if (request == null || String.isBlank(request.serialNumber)) continue;
            Equipment__c unit = equipmentBySerial.get(request.serialNumber.trim().toUpperCase());
            if (unit == null || !accessibleAccountIds.contains(unit.Account__c)) continue;
            Coverage_Plan__c plan = plansById.get(unit.Current_Coverage_Plan__c);
            if (unit.Current_Coverage_Plan__c != null && (plan == null
                    || !accessibleAccountIds.contains(plan.Account__c)
                    || plan.Start_Date__c == null || plan.End_Date__c == null)) continue;

            Result result = results[i];
            result.coverageAvailable = true;
            result.message = null;
            result.coveragePosition = Label.AI_Coverage_Not_Covered;
            if (plan == null) continue;
            result.coverageEndDate = plan.End_Date__c;
            if (plan.Status__c == 'Active') {
                if (plan.End_Date__c < today) result.coveragePosition = Label.AI_Coverage_Expired;
                else if (plan.Start_Date__c <= today) result.coveragePosition = Label.AI_Coverage_Covered;
            }
        }
        return results;
    }
}
