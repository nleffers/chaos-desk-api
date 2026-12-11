# Purges blobs left unattached for over 2 days, every night (api#110; config/recurring.yml). The
# only blobs are raw inbound emails. Action Mailbox uploads one before inserting its inbound email
# row, and when the same email arrives twice the second insert fails quietly, leaving that upload
# attached to nothing: a row and a file no one deletes. The pattern and the 2 days are Rails' own
# (the Active Storage guide, "Purging Unattached Uploads"). 2 days only has to outlast the moments a
# blob is unattached on purpose: milliseconds between upload and insert, or the seconds before a
# PurgeJob that incineration queued runs. If this gets there first, that PurgeJob finds the blob
# gone and discards itself. Active Storage's tables have no RLS and aren't tenant-scoped, so it
# needs no tenant, and the PurgeJobs it queues carry none.
class UnattachedBlobsCleanupJob < ApplicationJob
  queue_as :default

  WINDOW = 2.days

  # Returns how many blobs it queued for purging. find_each reads them in batches of 1,000.
  def perform
    queued = 0
    ActiveStorage::Blob.unattached.where(created_at: ..WINDOW.ago).find_each do |blob|
      blob.purge_later
      queued += 1
    end
    Rails.logger.info("UnattachedBlobsCleanupJob: queued #{queued} unattached blobs for purging")
    queued
  end
end
