# The sizes the load-test data comes in (api#87), from docs/traffic-model.md: record 0001's 500
# companies of 10 people, and 100,000 messages a day across them, for 30 days, 1 year or 3 years.
# `tiny` is for CI: 5 companies, 3 days, at the same rate per company.
module LoadTest
  Size = Data.define(:name, :companies, :days)

  class Size
    PEOPLE_PER_COMPANY = 10
    # 100,000 messages a day across 500 companies (record 0001).
    MESSAGES_PER_COMPANY_PER_DAY = 200
    # Company i's share of the volume is proportional to 1 / i**SKEW (traffic model A8). With 500
    # companies, the biggest has 4.6 times the average and the smallest 0.71 times.
    SKEW = 0.3
    # Most tickets have 1 to 7 messages, evenly spread (average 4, traffic model A2); 1 in
    # LONG_TICKET_EVERY has LONG_TICKET_MESSAGES, so long conversations get tested too.
    MOST_TICKETS_MAX_MESSAGES = 7
    LONG_TICKET_EVERY = 1000
    LONG_TICKET_MESSAGES = 40
    MEAN_MESSAGES_PER_TICKET =
      (1 - 1.0 / LONG_TICKET_EVERY) * (1 + MOST_TICKETS_MAX_MESSAGES) / 2.0 + LONG_TICKET_MESSAGES.to_f / LONG_TICKET_EVERY
    # Each customer opens 3 tickets over the period (traffic model A10).
    TICKETS_PER_CUSTOMER = 3

    ALL = [
      new(name: "tiny", companies: 5, days: 3),
      new(name: "month", companies: 500, days: 30),
      new(name: "year", companies: 500, days: 365),
      new(name: "three_years", companies: 500, days: 1095)
    ].index_by(&:name).freeze

    def self.fetch(name)
      ALL.fetch(name.to_s) { raise ArgumentError, "unknown size #{name.inspect}: use #{ALL.keys.join(', ')}" }
    end

    def people = companies * PEOPLE_PER_COMPANY
    def messages_per_day = companies * MESSAGES_PER_COMPANY_PER_DAY
    def expected_messages = messages_per_day * days
    def tickets_per_day = messages_per_day / MEAN_MESSAGES_PER_TICKET
    def expected_tickets = tickets_per_day * days

    # Each company's share of the volume, biggest first, adding up to 1.
    def shares
      weights = (1..companies).map { |rank| rank**-SKEW }
      total = weights.sum
      weights.map { |weight| weight / total }
    end

    # How many customers each company gets: one per TICKETS_PER_CUSTOMER of its expected tickets.
    def customers_per_company
      shares.map { |share| [ (expected_tickets * share / TICKETS_PER_CUSTOMER).ceil, 1 ].max }
    end
  end
end
