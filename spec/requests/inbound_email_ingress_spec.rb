require "rails_helper"

# Action Mailbox's relay ingress (api#51): the Email Worker posts each raw email here.
RSpec.describe "The inbound email ingress", type: :request do
  let(:path) { "/rails/action_mailbox/relay/inbound_emails" }
  let(:password) { "ingress-test-password" }
  let(:source) do
    "From: Zoe <zoe@example.test>\r\nTo: support@acme.example.test\r\n" \
      "X-Original-To: support+acme@in.example.test\r\nSubject: Help\r\nMessage-ID: <one@example.test>\r\n\r\nHi"
  end

  around do |example|
    previous = ENV["RAILS_INBOUND_EMAIL_PASSWORD"]
    ENV["RAILS_INBOUND_EMAIL_PASSWORD"] = password
    example.run
  ensure
    ENV["RAILS_INBOUND_EMAIL_PASSWORD"] = previous
  end

  def post_email(body = source, content_type: "message/rfc822", credentials: password)
    headers = { "Content-Type" => content_type }
    headers["Authorization"] = ActionController::HttpAuthentication::Basic.encode_credentials("actionmailbox", credentials) if credentials
    post path, params: body, headers: headers
  end

  it "stores a raw email and queues its routing" do
    expect { post_email }.to change(ActionMailbox::InboundEmail, :count).by(1)
      .and have_enqueued_job(ActionMailbox::RoutingJob)

    expect(response).to have_http_status(:no_content)
    expect(ActionMailbox::InboundEmail.last.source).to eq source
  end

  it "stores the same email only once" do
    post_email

    expect { post_email }.not_to change(ActionMailbox::InboundEmail, :count)
  end

  it "refuses a post without the password" do
    expect { post_email(credentials: nil) }.not_to change(ActionMailbox::InboundEmail, :count)
    expect(response).to have_http_status(:unauthorized)

    post_email(credentials: "wrong")
    expect(response).to have_http_status(:unauthorized)
  end

  it "refuses anything but message/rfc822" do
    expect { post_email(content_type: "text/plain") }.not_to change(ActionMailbox::InboundEmail, :count)
    expect(response).to have_http_status(:unsupported_media_type)
  end
end
