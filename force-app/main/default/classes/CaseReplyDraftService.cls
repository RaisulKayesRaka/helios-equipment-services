public with sharing class CaseReplyDraftService {

    private static final String TEMPLATE_API_NAME = 'Draft_Customer_Reply';

    public class ReplyDraftException extends Exception {}

    public interface ReplyGenerator {
        String generate(Id caseId, Id equipmentId, String coveragePosition);
    }

    @TestVisible
    private static ReplyGenerator generator = new PromptTemplateReplyGenerator();

    // ---------- Public entry point ----------

    public static String draftReply(Id caseId) {
        List<Case> cases = [
            SELECT Id, Equipment__c, Equipment__r.Id, Coverage_Position__c
            FROM Case
            WHERE Id = :caseId
            WITH USER_MODE
            LIMIT 1
        ];
        if (cases.isEmpty()) {
            throw new ReplyDraftException(Label.AI_Reply_Case_Not_Found);
        }
        Case caseRecord = cases[0];
        // Equipment__r is null when no unit is linked OR the user cannot see it
        if (caseRecord.Equipment__r == null) {
            throw new ReplyDraftException(Label.AI_Reply_No_Equipment);
        }
        return generator.generate(
            caseRecord.Id, caseRecord.Equipment__c, caseRecord.Coverage_Position__c
        );
    }

    // ---------- Request building ----------

    @TestVisible
    private static ConnectApi.EinsteinPromptTemplateGenerationsInput buildRequest(
        Id caseId, Id equipmentId, String coveragePosition
    ) {
        ConnectApi.EinsteinPromptTemplateGenerationsInput request =
            new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        request.isPreview = false;
        request.inputParams = new Map<String, ConnectApi.WrappedValue>{
            'Input:Case' => wrapRecord(caseId),
            'Input:Equipment' => wrapRecord(equipmentId),
            'Input:CoveragePosition' => wrapText(coveragePosition)
        };
        request.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
        request.additionalConfig.applicationName = 'PromptTemplateGenerationsInvocable';
        return request;
    }

    private static ConnectApi.WrappedValue wrapRecord(Id recordId) {
        ConnectApi.WrappedValue wrapped = new ConnectApi.WrappedValue();
        wrapped.value = new Map<String, String>{ 'id' => recordId };
        return wrapped;
    }

    private static ConnectApi.WrappedValue wrapText(String text) {
        ConnectApi.WrappedValue wrapped = new ConnectApi.WrappedValue();
        wrapped.value = text;
        return wrapped;
    }

    // ---------- Response reading ----------

    @TestVisible
    private static List<String> toTexts(
        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation response
    ) {
        List<String> texts = new List<String>();
        if (response != null && response.generations != null) {
            for (ConnectApi.EinsteinLLMGenerationItemOutput item : response.generations) {
                texts.add(item.text);
            }
        }
        return texts;
    }

    @TestVisible
    private static String extractText(List<String> generationTexts) {
        if (generationTexts == null || generationTexts.isEmpty()
                || String.isBlank(generationTexts[0])) {
            throw new ReplyDraftException(Label.AI_Reply_Unavailable);
        }
        return generationTexts[0];
    }

    // ---------- Real platform call ----------

    @TestVisible
    private class PromptTemplateReplyGenerator implements ReplyGenerator {
        public String generate(Id caseId, Id equipmentId, String coveragePosition) {
            ConnectApi.EinsteinPromptTemplateGenerationsRepresentation response;
            try {
                response = ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(
                    TEMPLATE_API_NAME, buildRequest(caseId, equipmentId, coveragePosition)
                );
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'Reply draft failed: ' + e.getMessage());
                throw new ReplyDraftException(Label.AI_Reply_Unavailable);
            }
            return extractText(toTexts(response));
        }
    }
}