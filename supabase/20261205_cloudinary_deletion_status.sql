-- OPTIONAL durable server-side deletion status for Cloudinary asset removal.
--
-- This migration is NOT required for correctness. The Flutter client already
-- persists independent Cloudinary deletion retry state in Hive
-- (ImageSyncMetadata.cloudinaryDeletion*), which survives app restart, and the
-- Cloudinary Admin API destroy call is idempotent ("not found" == success).
--
-- The column below is provided only so an operator can audit, after an app
-- reinstall or a lost local Hive box, which cancelled assets have already been
-- removed from Cloudinary. It is purely additive:
--   * It does not weaken RLS or grant any new table privileges.
--   * It keeps every existing cancellation record and tombstone intact.
--   * The Edge Function (cloudinary-delete-image) does not depend on it.
--
-- Tradeoff: without this column, recovery relies on the local Hive metadata;
-- if that is lost, a cancelled-but-not-yet-deleted asset could remain orphaned
-- in Cloudinary until the client re-registers the cancellation. With the column,
-- that recovery is durable server-side at the cost of one nullable column and a
-- single UPDATE per successful deletion (performed out of band, not by this
-- migration).

ALTER TABLE public.customer_image_cancellations
  ADD COLUMN IF NOT EXISTS cloudinary_deleted_at timestamptz;

COMMENT ON COLUMN public.customer_image_cancellations.cloudinary_deleted_at IS
  'Set when the Cloudinary asset for this cancellation has been destroyed. NULL means deletion is still pending or was never required.';