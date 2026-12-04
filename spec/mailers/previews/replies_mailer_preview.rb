# In development: http://localhost:3000/rails/mailers/replies_mailer/agent_reply
class RepliesMailerPreview < ActionMailer::Preview
  # Made-up values: the mailer takes plain values, not records (RepliesMailer).
  def agent_reply
    RepliesMailer.agent_reply(
      customer_email_address: "zoe@example.test", customer_name: "Zoë Customer",
      company_name: "Acme", company_handle: "acme", reply_token: Ticket.generate_reply_token,
      subject: "Printer on fire", body: "On our way.\n\nThe <b>fire</b> team",
      message_id: RepliesMailer.new_message_id, references: [ "original@example.test" ]
    )
  end
end
