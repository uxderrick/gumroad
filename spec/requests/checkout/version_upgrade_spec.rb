# frozen_string_literal: true

require "spec_helper"

describe "Upgrade checkout", type: :request do
  include Devise::Test::IntegrationHelpers

  before { host! DOMAIN }
  let(:product) { create(:product, price_cents: 800, paid_version_upgrades: true) }
  let(:category) { create(:variant_category, link: product, title: "Version") }
  let(:essential) { create(:variant, variant_category: category, name: "Essential") }
  let!(:professional) { create(:variant, variant_category: category, name: "Professional", price_difference_cents: 700) }
  let(:buyer) { create(:user) }
  let!(:purchase) { create(:purchase, purchaser: buyer, link: product, variant_attributes: [essential], price_cents: 500) }

  it "opens the quoted version from the Library with only the buyer's actual credit" do
    sign_in buyer
    choice = LibraryPresenter.new(buyer).library_props[:results].sole[:purchase][:upgrades].sole
    expect(choice).to include(name: "Professional", price: "$10")
    get choice[:url], headers: { "X-Inertia" => "true" }
    expect(response).to be_successful
    line = response.parsed_body.dig("props", "cart", "items").sole
    expect(line).to include("price" => 1000, "option_id" => professional.external_id)
    expect(line["upgrade"]).to include("from" => purchase.external_id, "credit" => "$5")
    expect(line["product"]["has_offer_codes"]).to be(false)
  end

  it "rejects another buyer and a stale link after opt-out" do
    url = checkout_path(upgrade_from: purchase.external_id, option: professional.external_id)
    sign_in create(:user)
    get url
    expect(response).to redirect_to(library_path)
    sign_in buyer
    product.update!(paid_version_upgrades: false)
    get url
    expect(response).to redirect_to(library_path)
  end
end
