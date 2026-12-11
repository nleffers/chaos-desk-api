require "rails_helper"

# The nightly purge of blobs left attached to nothing (api#110; config/recurring.yml).
RSpec.describe UnattachedBlobsCleanupJob, type: :job do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:source) do
    [ "From: zoe@example.test", "To: support@example.test", "Subject: Printer on fire",
      "Message-ID: <printer-on-fire@example.test>", "", "It's on fire." ].join("\r\n")
  end

  def file_exists?(blob)
    blob.service.exist?(blob.key)
  end

  # The bug this job cleans up after, as the relay ingress meets it: the same email twice.
  it "is needed: a duplicate delivery leaves its raw email's blob attached to nothing" do
    first = ActionMailbox::InboundEmail.create_and_extract_message_id!(source)
    second = ActionMailbox::InboundEmail.create_and_extract_message_id!(source)

    expect(second).to be_nil
    expect(ActionMailbox::InboundEmail.count).to eq 1
    expect(ActiveStorage::Blob.count).to eq 2
    orphan = ActiveStorage::Blob.unattached.sole
    expect(orphan).not_to eq first.raw_email.blob
    expect(file_exists?(orphan)).to be true
  end

  it "purges that blob and its file once it's over 2 days old, and keeps the email's own" do
    kept = ActionMailbox::InboundEmail.create_and_extract_message_id!(source).raw_email.blob
    ActionMailbox::InboundEmail.create_and_extract_message_id!(source)
    orphan = ActiveStorage::Blob.unattached.sole

    travel(2.days + 1.minute) do
      expect(described_class.perform_now).to eq 1
      perform_enqueued_jobs(only: ActiveStorage::PurgeJob)
    end

    expect(ActiveStorage::Blob.exists?(orphan.id)).to be false
    expect(file_exists?(orphan)).to be false
    expect(ActiveStorage::Blob.exists?(kept.id)).to be true
    expect(file_exists?(kept)).to be true
  end

  it "keeps an unattached blob younger than 2 days" do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(source), filename: "message.eml")

    travel(2.days - 1.minute) do
      expect(described_class.perform_now).to eq 0
    end

    expect(ActiveStorage::Blob.exists?(blob.id)).to be true
    expect(file_exists?(blob)).to be true
  end

  it "runs with no tenant, and the purge jobs it queues carry none" do
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(source), filename: "message.eml")
    Tenant.switch!(nil)

    travel(2.days + 1.minute) do
      expect { described_class.perform_now }.to have_enqueued_job(ActiveStorage::PurgeJob)
    end

    expect(enqueued_jobs.map { |job| job["current_tenant"] }).to all(be_nil)
  end

  it "logs how many it queued" do
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(source), filename: "message.eml")
    allow(Rails.logger).to receive(:info).and_call_original

    travel(2.days + 1.minute) { described_class.perform_now }

    expect(Rails.logger).to have_received(:info).with("UnattachedBlobsCleanupJob: queued 1 unattached blobs for purging")
  end
end
