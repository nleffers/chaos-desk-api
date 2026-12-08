require "rails_helper"

# The load-test sizes against docs/traffic-model.md (api#87).
RSpec.describe LoadTest::Size do
  describe ".fetch" do
    it "finds a size by name" do
      expect(described_class.fetch("year").days).to eq(365)
      expect(described_class.fetch(:month).days).to eq(30)
    end

    it "names the sizes when given an unknown one" do
      expect { described_class.fetch("decade") }
        .to raise_error(ArgumentError, "unknown size \"decade\": use tiny, month, year, three_years")
    end
  end

  describe "the target sizes" do
    it "has record 0001's 500 companies of 10 people and 100,000 messages a day" do
      %w[month year three_years].each do |name|
        size = described_class.fetch(name)
        expect(size.companies).to eq(500)
        expect(size.people).to eq(5_000)
        expect(size.messages_per_day).to eq(100_000)
      end
    end

    it "reaches about 110M messages in 3 years, and the traffic model's tickets within 1%" do
      size = described_class.fetch("three_years")
      expect(size.expected_messages).to eq(109_500_000)
      # The traffic model's 27.4M assumes exactly 4 messages a ticket; the long tickets make it 4.036.
      expect(size.expected_tickets).to be_within(27_375_000 * 0.01).of(27_375_000)
    end
  end

  describe "#shares" do
    let(:shares) { described_class.fetch("year").shares }

    it "adds up to 1, biggest first" do
      expect(shares.sum).to be_within(1e-9).of(1)
      expect(shares).to eq(shares.sort.reverse)
    end

    it "gives the biggest company about 4.6 times the average and the smallest about 0.71" do
      average = 1.0 / shares.size
      expect(shares.first / average).to be_within(0.05).of(4.6)
      expect(shares.last / average).to be_within(0.01).of(0.71)
    end
  end

  describe "#customers_per_company" do
    it "gives each company one customer per 3 of its tickets, at least one" do
      size = described_class.fetch("year")
      expect(size.customers_per_company.sum).to be_within(size.companies).of(size.expected_tickets / 3)
      expect(described_class.fetch("tiny").customers_per_company).to all(be >= 1)
    end
  end
end

RSpec.describe LoadTest::Generator do
  describe ".handle" do
    it "makes handles the Company model accepts, ranked by size" do
      expect(described_class.handle(1)).to eq("load-test-001")
      [ 1, 250, 500 ].each { |rank| expect(described_class.handle(rank)).to match(Company::HANDLE_FORMAT) }
    end
  end
end
