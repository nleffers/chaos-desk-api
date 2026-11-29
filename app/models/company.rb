class Company < ApplicationRecord
  has_many :tickets

  validates :name, presence: true
end
