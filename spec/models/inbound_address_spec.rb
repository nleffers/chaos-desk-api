require "rails_helper"

RSpec.describe InboundAddress do
  describe ".support_handle" do
    it "gives the handle in a support address, in any capitalisation" do
      expect(described_class.support_handle("support+acme@in.example.test")).to eq "acme"
      expect(described_class.support_handle("Support+ACME-Help@In.Example.Test")).to eq "acme-help"
    end

    it "gives nil for anything else" do
      expect(described_class.support_handle("support@in.example.test")).to be_nil
      expect(described_class.support_handle("reply+abc@in.example.test")).to be_nil
      expect(described_class.support_handle("support+acme")).to be_nil
      expect(described_class.support_handle("support+ac_me@in.example.test")).to be_nil
      expect(described_class.support_handle(nil)).to be_nil
    end
  end

  describe ".envelope_recipient" do
    def mail(source)
      Mail.new(source)
    end

    it "reads the first X-Original-To" do
      source = "X-Original-To: support+acme@in.example.test\r\nX-Original-To: support+beta@in.example.test\r\n" \
        "From: zoe@example.test\r\n\r\nHi"

      expect(described_class.envelope_recipient(mail(source))).to eq "support+acme@in.example.test"
    end

    it "accepts an address in angle brackets" do
      source = "X-Original-To: <support+acme@in.example.test>\r\nFrom: zoe@example.test\r\n\r\nHi"

      expect(described_class.envelope_recipient(mail(source))).to eq "support+acme@in.example.test"
    end

    it "ignores To and Cc" do
      source = "To: support+acme@in.example.test\r\nCc: support+beta@in.example.test\r\nFrom: zoe@example.test\r\n\r\nHi"

      expect(described_class.envelope_recipient(mail(source))).to be_nil
    end
  end
end
