# Deletes expired sessions every night (api#60; config/recurring.yml). They're already refused on
# every request (Session#live?); this only keeps the table from growing. Sessions have no RLS and
# aren't tenant-scoped, so it needs no tenant.
class ExpiredSessionsCleanupJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 1_000

  # Returns how many were deleted. In batches, so one run never holds a long lock.
  def perform
    deleted = 0
    loop do
      batch = Session.expired.limit(BATCH_SIZE).delete_all
      deleted += batch
      break if batch < BATCH_SIZE
    end
    Rails.logger.info("ExpiredSessionsCleanupJob: deleted #{deleted} expired sessions")
    deleted
  end
end
