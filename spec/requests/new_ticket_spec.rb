require "rails_helper"

# POST /tickets (api#56): an agent opens a ticket for a customer, and its first message is emailed.
RSpec.describe "Opening a ticket", type: :request do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }
  let!(:bob) { create_user!(company: acme, email_address: "bob@acme.test", role: "agent") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@globex.test") }

  # Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL request in test.
  before { https! }

  after do
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    ActionMailer::Base.deliveries.clear
    Tenant.switch!(nil)
  end

  def sign_in
    post "/session", params: { email_address: "ann@acme.test", password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)
  end

  def open_ticket(**overrides)
    params = { customer_email_address: "zoe@example.test", customer_name: "Zoë Customer",
               subject: "Your service visit", body: "We'll be there on Tuesday." }.merge(overrides)
    post "/tickets", params: params, as: :json, headers: allowed_origin_headers
  end

  def as(company)
    Tenant.switch!(company.id)
    yield
  ensure
    Tenant.switch!(nil)
  end

  def mail_jobs
    ActiveJob::Base.queue_adapter.enqueued_jobs.select { |job| job["job_class"] == "MailDeliveryJob" }
  end

  # Runs the queued mail the way a worker does: no tenant anywhere (MailDeliveryJob).
  def deliver_queued_mail
    Tenant.switch!(nil)
    mail_jobs.each { |job| ActiveJob::Base.execute(job) }
    ActionMailer::Base.deliveries.last
  end

  it "refuses a request without a session" do
    open_ticket

    expect(response).to have_http_status(:unauthorized)
    expect(as(acme) { Ticket.count }).to eq 0
  end

  it "opens the ticket for a new customer, open and unassigned, with the agent's first message" do
    sign_in

    open_ticket

    expect(response).to have_http_status(:created)
    ticket = as(acme) { Ticket.includes(:customer).sole }
    expect(ticket).to have_attributes(subject: "Your service visit", status: "open", assignee_id: nil)
    expect(ticket.customer).to have_attributes(email_address: "zoe@example.test", name: "Zoë Customer")
    message = as(acme) { Message.includes(:user).sole }
    expect(message).to have_attributes(ticket_id: ticket.id, user: ann, customer: nil, body: "We'll be there on Tuesday.")
    body = response.parsed_body["ticket"]
    expect(body).to include("id" => ticket.id, "status" => "open", "assignee" => nil,
      "customer" => { "id" => ticket.customer_id, "name" => "Zoë Customer", "email_address" => "zoe@example.test" })
    expect(body["messages"].map { |m| m["author"] }).to eq([ { "type" => "agent", "id" => ann.id, "email_address" => "ann@acme.test" } ])
  end

  it "assigns the ticket when asked" do
    sign_in

    open_ticket(assignee_id: bob.id)

    expect(response.parsed_body.dig("ticket", "assignee")).to eq("id" => bob.id, "email_address" => "bob@acme.test")
  end

  it "reuses an existing customer and keeps their name" do
    zoe = create_customer!(company: acme, email_address: "zoe@example.test", name: "Zoë Original")
    sign_in

    open_ticket(customer_email_address: " Zoe@Example.TEST ", customer_name: "Someone Else")

    expect(as(acme) { Customer.all.to_a }).to eq [ zoe ]
    expect(as(acme) { Customer.find(zoe.id).name }).to eq "Zoë Original"
    expect(as(acme) { Ticket.sole.customer_id }).to eq zoe.id
  end

  it "makes a separate customer from another company's with the same address" do
    globex_zoe = create_customer!(company: globex, email_address: "zoe@example.test")
    sign_in

    open_ticket

    acme_customer = as(acme) { Customer.sole }
    expect(acme_customer.id).not_to eq globex_zoe.id
    expect(acme_customer.company_id).to eq acme.id
    expect(as(globex) { Ticket.count }).to eq 0
  end

  it "emails the first message from the company, with its own subject and the ticket's reply address" do
    sign_in

    open_ticket
    mail = deliver_queued_mail

    ticket = as(acme) { Ticket.sole }
    expect(mail[:to].value).to eq "\"Zoë Customer\" <zoe@example.test>"
    expect(mail[:from].value).to eq "Acme <acme@chaosdesk-mail.example.test>"
    expect(mail.reply_to).to eq [ "reply+#{ticket.reply_token}@in.example.test" ]
    expect(ticket.reply_token).to match(/\A[a-z0-9]{25}\z/)
    expect(mail.subject).to eq "Your service visit"
    expect(mail.message_id).to eq as(acme) { Message.sole.email_message_id }
    expect(mail.header["In-Reply-To"]).to be_nil
    expect(mail.header["References"]).to be_nil
    expect(mail.text_part.body.to_s).to include("We'll be there on Tuesday.")
  end

  it "refuses a missing or malformed address, a blank subject and an empty message, all at once" do
    sign_in

    open_ticket(customer_email_address: "not an address", subject: " ", body: "")

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => [
      "Customer email address is invalid", "Subject can't be blank", "Body can't be blank"
    ])
    expect(as(acme) { [ Ticket.count, Customer.count ] }).to eq [ 0, 0 ]
    expect(mail_jobs).to be_empty
  end

  it "gives the same 422 for another company's person as for someone who doesn't exist" do
    sign_in

    open_ticket(assignee_id: gil.id)
    other_company = [ response.status, response.parsed_body ]
    open_ticket(assignee_id: User.unscoped.maximum(:id) + 1000)
    missing = [ response.status, response.parsed_body ]

    expect(other_company).to eq([ 422, { "errors" => [ "Assignee must be someone in your company" ] } ])
    expect(missing).to eq(other_company)
    expect(as(acme) { Ticket.count }).to eq 0
  end

  it "refuses someone whose invitation is still pending (api#57)" do
    cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
    sign_in

    open_ticket(assignee_id: cat.id)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => [ "Assignee must be someone in your company" ])
    expect(as(acme) { Ticket.count }).to eq 0
  end
end
