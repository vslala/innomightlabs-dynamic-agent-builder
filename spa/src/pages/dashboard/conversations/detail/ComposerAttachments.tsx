import { ImageAttachmentChip } from "../../../../components/chat/ImageAttachmentChip";
import { DocumentChip } from "../../../../components/chat/DocumentChip";
import type { useConversationImages } from "../../../../hooks/useConversationImages";
import type { useConversationDocuments } from "../../../../hooks/useConversationDocuments";
import { documentStatusLabel, isInFlight } from "../../../../lib/documents";

interface ComposerAttachmentsProps {
  images: ReturnType<typeof useConversationImages>;
  documents: ReturnType<typeof useConversationDocuments>;
}

/** Everything that goes with the next message: images and documents, uploading as soon as they are added. */
export function ComposerAttachments({ images, documents }: ComposerAttachmentsProps) {
  return (
    <>
      {images.images.map((image) => (
        <ImageAttachmentChip
          key={image.localId}
          image={image}
          onRemove={() => images.removeImage(image.localId)}
          onRetry={() => images.retryImage(image.localId)}
        />
      ))}
      {documents.documents.map((attached) => (
        <DocumentChip
          key={attached.document_id}
          filename={attached.filename}
          label={documentStatusLabel(attached.status, attached.error)}
          state={attached.status === "failed" ? "failed" : isInFlight(attached.status) ? "busy" : "ready"}
          error={attached.error}
          onRemove={() => void documents.removeDocument(attached)}
        />
      ))}
      {documents.uploading.map((upload) => (
        <DocumentChip key={upload.localId} filename={upload.filename} label="Uploading" state="busy" />
      ))}
    </>
  );
}
