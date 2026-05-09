import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { logger } from "firebase-functions";

// Eventarc 代替: Firestore aggregate event sub-collection への書き込みを検知し
// outbox-publisher の HTTP endpoint へ POST する。
// 本番 Eventarc は collection prefix で filter 可能だが Firebase Functions Emulator は
// concrete document path pattern を要求するため、 Aggregate 名を明示的に列挙して
// trigger を fan out する。

const OUTBOX_PUBLISHER_URL =
  process.env.OUTBOX_PUBLISHER_URL ?? "http://outbox-publisher:8080/";

const aggregates: ReadonlyArray<string> = [
  "Aggregate__Dispatch__MessageDispatch",
  "Aggregate__Delivery__Message",
  "Aggregate__CallerManagement__Caller",
  "Aggregate__TemplateManagement__Template",
  "Aggregate__SuppressionAndOptOut__SuppressionEntry",
  "Aggregate__WebhookIngestion__InboundWebhookEvent",
];

function buildTrigger(aggregate: string) {
  return onDocumentWritten(
    `${aggregate}/{aggregateId}/Events__Outbox/{eventId}`,
    async (event) => {
      const after = event.data?.after?.data();
      if (!after) {
        logger.debug("skipping delete-only event", {
          aggregate,
          aggregateId: event.params.aggregateId,
          eventId: event.params.eventId,
        });
        return;
      }
      const payload = {
        aggregate,
        aggregateId: event.params.aggregateId,
        eventId: event.params.eventId,
        data: after,
      };
      try {
        const res = await fetch(OUTBOX_PUBLISHER_URL, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify(payload),
        });
        logger.info("outbox-publisher push", {
          aggregate,
          eventId: event.params.eventId,
          status: res.status,
        });
      } catch (err) {
        logger.error("outbox-publisher push failed", {
          aggregate,
          eventId: event.params.eventId,
          err: err instanceof Error ? err.message : String(err),
        });
      }
    }
  );
}

export const dispatchOutbox = buildTrigger(aggregates[0]);
export const deliveryOutbox = buildTrigger(aggregates[1]);
export const callerManagementOutbox = buildTrigger(aggregates[2]);
export const templateManagementOutbox = buildTrigger(aggregates[3]);
export const suppressionAndOptOutOutbox = buildTrigger(aggregates[4]);
export const webhookIngestionOutbox = buildTrigger(aggregates[5]);
