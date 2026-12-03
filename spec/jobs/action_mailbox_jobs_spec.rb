require "rails_helper"

# Action Mailbox's jobs inherit ActiveJob::Base, not ApplicationJob; config/initializers/
# action_mailbox.rb gives them DropsCarriedTenant (api#51, record 0001).
RSpec.describe "Action Mailbox's jobs and the tenant" do
  let!(:acme) { create_company!(name: "Acme") }

  after { Tenant.switch!(nil) }

  [ ActionMailbox::RoutingJob, ActionMailbox::IncinerationJob ].each do |job_class|
    it "#{job_class.name} carries no tenant, even when queued inside one" do
      Tenant.switch!(acme.id)

      expect(job_class.new.serialize["current_tenant"]).to be_nil
    end
  end
end
