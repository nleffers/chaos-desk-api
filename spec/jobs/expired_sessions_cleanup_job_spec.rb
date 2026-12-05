require "rails_helper"

# The nightly cleanup of expired sessions (api#60; config/recurring.yml).
RSpec.describe ExpiredSessionsCleanupJob, type: :job do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test") }

  # Made under the tenant: creating a session checks its user exists, and users are tenant-scoped.
  # The job itself only deletes, so it runs with no tenant.
  def session_at(last_seen:, created:)
    Tenant.switch!(acme.id)
    Session.create!(company_id: acme.id, user_id: ann.id, last_seen_at: last_seen, created_at: created)
  ensure
    Tenant.switch!(nil)
  end

  it "deletes sessions past either limit, keeps live ones, and needs no tenant" do
    live = session_at(last_seen: 1.hour.ago, created: 3.days.ago)
    idle = session_at(last_seen: 15.days.ago, created: 20.days.ago)
    too_old = session_at(last_seen: 1.hour.ago, created: 31.days.ago)
    Tenant.switch!(nil)

    expect(described_class.perform_now).to eq 2

    expect(Session.pluck(:id)).to eq [ live.id ]
    expect(Session.where(id: [ idle.id, too_old.id ])).to be_empty
  end

  it "works through more than one batch" do
    stub_const("#{described_class}::BATCH_SIZE", 2)
    5.times { session_at(last_seen: 15.days.ago, created: 20.days.ago) }

    expect(described_class.perform_now).to eq 5
    expect(Session.count).to eq 0
  end

  it "agrees with the rule requests use (Session#live?)" do
    sessions = [
      session_at(last_seen: 1.hour.ago, created: 3.days.ago),
      session_at(last_seen: 15.days.ago, created: 20.days.ago),
      session_at(last_seen: 1.hour.ago, created: 31.days.ago)
    ]

    expect(Session.live.pluck(:id)).to match_array(sessions.select(&:live?).map(&:id))
    expect(Session.expired.pluck(:id)).to match_array(sessions.reject(&:live?).map(&:id))
  end

  it "is scheduled daily in production's recurring tasks, which staging also runs" do
    config = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/recurring.yml")).deep_symbolize_keys
    entry = config.fetch(:production).fetch(:delete_expired_sessions)
    task = SolidQueue::RecurringTask.from_configuration(:delete_expired_sessions, **entry)

    expect(task).to be_valid
    expect(task.class_name).to eq "ExpiredSessionsCleanupJob"
  end
end
