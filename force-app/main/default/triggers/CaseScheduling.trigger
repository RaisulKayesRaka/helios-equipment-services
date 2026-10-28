trigger CaseScheduling on Case (after update) {
    CaseSchedulingService.handleCaseUpdates(Trigger.new, Trigger.oldMap);
}