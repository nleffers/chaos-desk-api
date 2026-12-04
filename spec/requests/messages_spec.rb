require "rails_helper"

# An agent's reply (api#54): saved, then emailed, under both tenancy layers (record 0001).
RSpec.describe "Agent replies", type: :request do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }
  let!(:zoe) { create_customer!(company: acme, email_address: "zoe@example.test", name: "Zoë Customer") }
  let!(:ticket) { create_ticket!(company: acme, subject: "Printer on fire", customer: zoe) }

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

  def reply(ticket_id = ticket.id, body: "On our way.", headers: allowed_origin_headers)
    post "/tickets/#{ticket_id}/messages", params: { body: body }, as: :json, headers: headers
  end

  # Reads under a company's tenant, then clears it.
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
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    ActionMailer::Base.deliveries.last
  end

  it "refuses a request without a session" do
    reply

    expect(response).to have_http_status(:unauthorized)
    expect(as(acme) { Message.count }).to eq 0
  end

  it "refuses a request from a page that isn't the app (the Origin check)" do
    sign_in

    reply(headers: { "Origin" => "https://evil.example.test" })

    expect(response).to have_http_status(:forbidden)
    expect(as(acme) { Message.count }).to eq 0
  end

  it "saves the reply as the signed-in agent's and returns it" do
    sign_in

    reply

    expect(response).to have_http_status(:created)
    message = as(acme) { Message.includes(:user).sole }
    expect(message).to have_attributes(body: "On our way.", user: ann, customer: nil, ticket_id: ticket.id)
    expect(message.email_message_id).to match(/\A[0-9a-f-]{36}@chaosdesk-mail\.example\.test\z/)
    expect(response.parsed_body).to eq("message" => {
      "id" => message.id, "body" => "On our way.", "created_at" => message.created_at.as_json,
      "author" => { "type" => "agent", "id" => ann.id, "email_address" => "ann@acme.test" }
    })
  end

  it "emails it to the customer from the company, with the ticket's reply address" do
    as(acme) { ticket.messages.create!(customer: zoe, body: "It is on fire.", email_message_id: "original@example.test") }
    sign_in

    reply
    mail = deliver_queued_mail

    token = as(acme) { Ticket.find(ticket.id).reply_token }
    expect(token).to match(/\A[a-z0-9]{25}\z/)
    expect(mail[:to].value).to eq "\"Zoë Customer\" <zoe@example.test>"
    expect(mail[:from].value).to eq "Acme <acme@chaosdesk-mail.example.test>"
    expect(mail.reply_to).to eq [ "reply+#{token}@in.example.test" ]
    expect(mail.subject).to eq "Re: Printer on fire"
    expect(mail.message_id).to eq as(acme) { Message.where(user: ann).sole.email_message_id }
    expect(mail.in_reply_to).to eq "original@example.test"
    expect(mail.references).to eq "original@example.test"
    expect(mail.text_part.body.to_s).to include("On our way.")
  end

  it "keeps the ticket's reply address for later replies, which thread under the earlier ones" do
    as(acme) { ticket.messages.create!(customer: zoe, body: "It is on fire.", email_message_id: "original@example.test") }
    sign_in
    reply(body: "On our way.")
    first = deliver_queued_mail

    reply(body: "Fire's out.")
    second = deliver_queued_mail

    expect(second.reply_to).to eq first.reply_to
    expect(second.in_reply_to).to eq first.message_id
    expect(second.references).to eq [ "original@example.test", first.message_id ]
  end

  it "refuses an empty reply, and saves and sends nothing" do
    sign_in

    reply(body: "   ")

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => [ "Body can't be blank" ])
    expect(as(acme) { Message.count }).to eq 0
    expect(as(acme) { Ticket.find(ticket.id).reply_token }).to be_nil
    expect(mail_jobs).to be_empty
  end

  it "gives the usual 404 for another company's ticket, and touches nothing" do
    globex_ticket = create_ticket!(company: globex, subject: "Globex's ticket")
    sign_in

    reply(globex_ticket.id)

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq("error" => "That ticket doesn't exist.")
    expect(as(globex) { [ Message.count, Ticket.find(globex_ticket.id).reply_token ] }).to eq [ 0, nil ]
    expect(mail_jobs).to be_empty
  end

  # With acts_as_tenant's scope removed from the query, RLS alone still hides Globex's ticket.
  it "still gives a 404 for another company's ticket with the app layer's scope removed" do
    globex_ticket = create_ticket!(company: globex, subject: "Globex's ticket")
    allow(Ticket).to receive(:includes).and_wrap_original { |_original, *args| Ticket.unscoped.includes(*args) }
    sign_in

    reply(globex_ticket.id)

    expect(Ticket).to have_received(:includes)
    expect(response).to have_http_status(:not_found)
    expect(as(globex) { Message.count }).to eq 0
  end
end
