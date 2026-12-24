# frozen_string_literal: true

require "spec_helper"

describe VersionUpgradeQuoteService do
  let(:product) { create(:product, price_cents: 800) }
  let(:category) { create(:variant_category, link: product, title: "Version") }
  let(:essential) { create(:variant, variant_category: category, name: "Essential") }
  let!(:professional) { create(:variant, variant_category: category, name: "Professional", price_difference_cents: 700) }
  let!(:ultimate) { create(:variant, variant_category: category, name: "Ultimate", price_difference_cents: 1700) }
  let(:buyer) { create(:user) }
  let(:paid) { 800 }
  let!(:purchase) { create(:purchase, purchaser: buyer, link: product, variant_attributes: [essential], price_cents: paid) }

  def quotes(user: buyer, code: nil)
    described_class.new(buyer: user, purchase: purchase.reload, code:).perform
  end

  it "quotes every higher version including a direct jump to Ultimate" do
    expect(quotes.map { |q| [q.variant, q.price_cents, q.credit_cents] }).to match_array([[professional, 700, 800], [ultimate, 1700, 800]])
  end

  context "when the buyer paid less than list price" do
    let(:paid) { 500 }

    it "lets FLASH30 beat a direct jump to Ultimate while credit still wins for Professional" do
      product.user.offer_codes.create!(code: "FLASH30", universal: true, amount_percentage: 30, auto_apply: true)
      by_version = quotes.index_by(&:variant)
      expect(by_version.fetch(ultimate)).to have_attributes(price_cents: 1750, credit_cents: 0, code: "FLASH30")
      expect(by_version.fetch(professional)).to have_attributes(price_cents: 1000, credit_cents: 500, code: nil)
    end

    it "credits the payment instead of the advertised price" do
      expect(quotes.map(&:price_cents)).to contain_exactly(1000, 2000)
    end
  end

  it "excludes tips from the credit" do
    create(:tip, purchase:, value_cents: 100)
    expect(quotes.map(&:credit_cents)).to eq([700, 700])
  end

  it "takes the cheaper price per version without stacking or spending credit on sale purchases" do
    product.user.offer_codes.create!(code: "FLASH30", universal: true, amount_percentage: 30, auto_apply: true)
    expect(quotes.map(&:price_cents)).to contain_exactly(700, 1700)
    create(:percentage_offer_code, products: [product], variants: [professional], code: "big", amount_percentage: 60)
    by_version = quotes(code: "big").index_by(&:variant)
    expect(by_version.fetch(professional)).to have_attributes(price_cents: 600, credit_cents: 0, code: "big")
    expect(by_version.fetch(ultimate)).to have_attributes(price_cents: 1700, credit_cents: 800, code: nil)
  end

  it "requires an authenticated owner" do
    expect(quotes(user: nil)).to be_empty
    expect(quotes(user: create(:user))).to be_empty
  end

  it "excludes inaccessible payments" do
    purchase.update!(is_access_revoked: true)
    expect(quotes).to be_empty
    purchase.update!(is_access_revoked: false, stripe_refunded: true)
    expect(quotes).to be_empty
  end

  it "does not quote sold out or cheaper options" do
    purchase.variant_attributes = [professional]
    ultimate.update!(max_purchase_count: 0)
    expect(quotes).to be_empty
  end

  it "keeps the original purchase independent when a sale ties the upgrade" do
    create(:offer_code, products: [product], amount_cents: 800, code: "match")
    expect(quotes(code: "match").first).to have_attributes(credit_cents: 0, code: "match")
  end

  it "does not credit a payment in a different currency" do
    purchase.update!(displayed_price_currency_type: "eur")
    expect(quotes).to be_empty
  end

  it "excludes partially refunded and multi-unit purchases" do
    purchase.update!(stripe_partially_refunded: true)
    expect(quotes).to be_empty
    purchase.update!(stripe_partially_refunded: false, quantity: 2)
    expect(quotes).to be_empty
  end

  context "after the discounted Essential buyer upgrades to Professional" do
    let(:paid) { 500 }
    let(:second) { create(:purchase, purchaser: buyer, link: product, variant_attributes: [professional], price_cents: 1000) }
    let!(:upgrade) { create(:version_upgrade, source_purchase: purchase, purchase: second, credit_cents: 500) }

    it "uses the full $15 without allowing the first purchase to be spent twice" do
      expect(quotes).to be_empty
      expect(described_class.new(buyer:, purchase: second).perform.sole).to have_attributes(variant: ultimate, price_cents: 1000, credit_cents: 1500)
      third = create(:purchase, purchaser: buyer, link: product, variant_attributes: [ultimate], price_cents: 1000)
      create(:version_upgrade, source_purchase: second, purchase: third, credit_cents: 1500)
      expect(VersionUpgrade.payments_for(buyer:, purchase: third)).to eq([purchase, second, third])
    end

    it "does not release the source for a second upgrade while the first remains paid" do
      expect(upgrade.update(released_at: Time.current)).to be(false)
      expect(quotes).to be_empty
    end

    it "invalidates dependent credit when a prior payment is disputed" do
      purchase.update!(chargeback_date: Time.current)
      expect(described_class.new(buyer:, purchase: second).perform).to be_empty
    end

    it "restores the original quote after the upgrade is refunded and released" do
      second.update!(stripe_refunded: true)
      upgrade.update!(released_at: Time.current)
      expect(quotes.map(&:price_cents)).to contain_exactly(1000, 2000)
      expect(described_class.new(buyer:, purchase: second).perform).to be_empty
    end
  end

  it "rejects a link to another buyer or an inflated credit" do
    second = create(:purchase, purchaser: create(:user), link: product, variant_attributes: [professional], price_cents: 700)
    expect(build(:version_upgrade, source_purchase: purchase, purchase: second, credit_cents: 800)).not_to be_valid
    second.update!(purchaser: buyer)
    expect(build(:version_upgrade, source_purchase: purchase, purchase: second, credit_cents: 900)).not_to be_valid
  end
end
