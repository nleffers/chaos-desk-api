require "rails_helper"

# Jobs and the tenant (api#15). Each job is queued while a company is the tenant, as a password
# reset request queues its email, then run through ActiveJob::Base.execute, the path a worker
# takes, with no tenant set anywhere.
RSpec.describe "Tenants in background jobs" do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }

  before do
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    Tenant.switch!(globex.id)
    create_ticket!(company: globex, subject: "Globex's ticket")
    Tenant.switch!(acme.id)
    create_ticket!(company: acme, subject: "Acme's ticket")
  end

  after do
    Tenant.switch!(nil)
    ActionMailer::Base.deliveries.clear
  end

  # Returns the job's data as queued. Copied first: acts_as_tenant deletes its key from the data
  # when it reads it.
  def queued_then_run_without_a_tenant
    data = ActiveJob::Base.queue_adapter.enqueued_jobs.last
    as_queued = data.deep_dup
    Tenant.switch!(nil)
    ActiveJob::Base.execute(data)
    as_queued
  end

  it "runs an ApplicationJob queued inside a tenant, with the tenant it is given" do
    stub_const("TicketCountJob", Class.new(ApplicationJob) do
      class << self
        attr_accessor :seen
      end

      def perform(company_id)
        with_tenant(company_id) do
          self.class.seen = {
            current: Current.company_id, acts_as_tenant: ActsAsTenant.current_tenant&.id,
            connection: ActiveRecord::Base.connection.select_value("SELECT current_setting('app.company_id', true)"),
            subjects: Ticket.pluck(:subject)
          }
        end
      end
    end)

    TicketCountJob.perform_later(acme.id)
    data = queued_then_run_without_a_tenant

    expect(data).to include("current_tenant" => nil)
    expect(TicketCountJob.seen).to eq(current: acme.id, acts_as_tenant: acme.id, connection: acme.id.to_s, subjects: [ "Acme's ticket" ])
    expect(Current.company_id).to be_nil
    expect(tenant_setting).to eq ""
  end

  it "delivers a mail queued inside a tenant, through MailDeliveryJob" do
    stub_const("CheckMailer", Class.new(ApplicationMailer) do
      def note(to) = mail(to: to, subject: "Check", body: "x")
    end)

    CheckMailer.note("pat@acme.test").deliver_later
    data = queued_then_run_without_a_tenant

    expect(data).to include("job_class" => "MailDeliveryJob", "current_tenant" => nil)
    expect(ActionMailer::Base.deliveries.map(&:to)).to eq [ [ "pat@acme.test" ] ]
  end

  # A mail's arguments are addresses and links (a reset link carries its token).
  it "keeps mail arguments out of the logs" do
    expect(MailDeliveryJob.log_arguments?).to be false
  end

  # Why the two above are needed: a job that skips them still hits acts_as_tenant's hook.
  it "still fails for a job outside ApplicationJob, which carries acts_as_tenant's tenant" do
    stub_const("BareJob", Class.new(ActiveJob::Base) { def perform = nil })

    BareJob.perform_later

    expect { queued_then_run_without_a_tenant }.to raise_error(ActsAsTenant::Errors::TenantNotFound)
  end
end
