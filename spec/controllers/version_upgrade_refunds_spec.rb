# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe PurchasesController, type: :controller do
  include_context "with user signed in as admin for seller"

  let(:seller) { create(:user) }
  let(:buyer) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 800, paid_version_upgrades: true) }
  let(:category) { create(:variant_category, link: product, title: "Version") }
  let(:paid) { 800 }
  let(:essential) { payment("Essential", 0, paid) }
  let(:professional) { payment("Professional", 700, 1500 - paid) }
  let(:ultimate) { payment("Ultimate", 1700, 1000) }
  let(:calls) { [] }
  let(:status) { "succeeded" }
  let(:declined) { nil }

  def payment(name, difference, price)
    variant = create(:variant, variant_category: category, name:, price_difference_cents: difference)
    create(:purchase, link: product, purchaser: buyer, price_cents: price, variant_attributes: [variant],
                      stripe_transaction_id: "ch_#{name}", is_paid_version_upgrade: difference.positive?)
  end

  before do
    create(:version_upgrade, source_purchase: essential, purchase: professional)
    create(:version_upgrade, source_purchase: professional, purchase: ultimate)
    allow_any_instance_of(User).to receive(:unpaid_balance_cents).and_return(10_000)
    allow(ChargeProcessor).to receive(:refund!) do |_, transaction_id, purchase:, **|
      calls << [transaction_id, purchase.total_transaction_cents]
      raise ChargeProcessorUnavailableError if purchase == declined

      id = "re_#{transaction_id}"
      double(id:, refund: double(id:, status:), flow_of_funds: FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -purchase.total_transaction_cents))
    end
  end

  it "previews only the latest sale, newest payment first, even after opt-out" do
    product.update!(paid_version_upgrades: false)
    expect(CustomerPresenter.new(purchase: essential).upgrade_refund_details).to eq(upgrade_payments: [])
    payments = CustomerPresenter.new(purchase: ultimate).upgrade_refund_details.fetch(:upgrade_payments)
    expect(payments.pluck(:refund_totals)).to eq([1000, 1700, 2500].map { |cents| [{ currency: "usd", cents: }] })
    expect(payments.pluck(:id, :version, :cents, :currency)).to eq([
                                                                     [ultimate.external_id, "Ultimate", 1000, "usd"],
                                                                     [professional.external_id, "Professional", 700, "usd"],
                                                                     [essential.external_id, "Essential", 800, "usd"]
                                                                   ])
  end

  it "keeps refund totals separate when the buyer paid in different currencies" do
    create(:purchase_presentment, purchase: ultimate, presentment_currency: Currency::CAD, presentment_total_cents: 1350)
    payments = CustomerPresenter.new(purchase: ultimate.reload).upgrade_refund_details.fetch(:upgrade_payments)

    expect(payments.first[:refund_totals]).to eq([{ currency: "cad", cents: 1350 }])
    expect(payments.last[:refund_totals]).to eq([{ currency: "cad", cents: 1350 }, { currency: "usd", cents: 1500 }])
  end

  def refund(*payments)
    put :refund, params: { id: ultimate.external_id, upgrade_payment_ids: payments.map(&:external_id), format: :json }
    response.parsed_body.fetch("success")
  end

  def library
    buyer.purchases.visible_in_library.to_a
  end

  it "restores only Professional after an ordinary full refund of Ultimate" do
    expect(library).to eq([ultimate])
    put :refund, params: { id: ultimate.external_id, format: :json }
    expect(response.parsed_body.fetch("success")).to be(true)
    expect(library).to eq([professional])
    expect(VersionUpgradeQuoteService.new(buyer:, purchase: professional).perform.sole.price_cents).to eq(1000)
    expect(ultimate.reload).to be_stripe_refunded
  end

  [800, 500].each do |amount|
    context "when Essential cost #{amount} cents" do
      let(:paid) { amount }

      it "restores Essential and credits only the original amount" do
        expect(refund(ultimate, professional)).to be(true)
        expect(calls).to eq([["ch_Ultimate", 1000], ["ch_Professional", 1500 - paid]])
        expect(library).to eq([essential])
        expect(VersionUpgrade.payments_for(buyer:, purchase: essential)).to eq([essential])
      end

      it "refunds the entire chain once, newest first" do
        expect(refund(ultimate, professional, essential)).to be(true)
        expect(library).to be_empty
        expect(calls).to eq([["ch_Ultimate", 1000], ["ch_Professional", 1500 - paid], ["ch_Essential", paid]])
        expect(Refund.where(purchase: [essential, professional, ultimate]).sum(:total_transaction_cents)).to eq(2500)
      end
    end
  end

  it "rejects skipped payments, partial upgrades and direct refunds of consumed credit" do
    expect(refund(ultimate, essential)).to be(false)
    expect(ultimate.refund!(refunding_user_id: seller.id, amount: "1")).to be(false)
    expect(essential.refund!(refunding_user_id: seller.id)).to be(false)
    expect(calls).to be_empty
    expect(library).to eq([ultimate])
  end

  it "rejects another sale or a payment list combined with an amount" do
    unrelated = create(:purchase, link: product, purchaser: buyer)
    expect(refund(ultimate, unrelated)).to be(false)
    put :refund, params: { id: ultimate.external_id, amount: "1", upgrade_payment_ids: [ultimate.external_id], format: :json }
    expect(response.parsed_body.fetch("success")).to be(false)
    expect(calls).to be_empty
    expect(library).to contain_exactly(ultimate, unrelated)
  end

  it "does not restore manually revoked access" do
    professional.update!(is_access_revoked: true)
    expect(ultimate.refund!(refunding_user_id: seller.id)).to be(true)
    expect(library).to be_empty
    expect(professional.reload).to be_is_access_revoked
  end

  it "does not spend restored credit if a settled refund subsequently fails" do
    expect(refund(ultimate)).to be(true)
    Purchase::HandleFailedRefundService.new(refund: ultimate.refunds.sole).perform
    expect(ultimate.reload).not_to be_stripe_refunded
    expect(library).to eq([ultimate])
    expect(VersionUpgrade.payments_for(buyer:, purchase: professional)).to be_empty
    expect(professional.refund!(refunding_user_id: seller.id)).to be(false)
  end

  it "keeps an unfinished checkout from hiding access or releasing credit" do
    ultimate.update_columns(purchase_state: "in_progress")
    expect(library).to eq([professional])
    expect(professional.refund!(refunding_user_id: seller.id)).to be(false)
    expect(calls).to be_empty
  end

  context "when the second processor call fails" do
    let(:declined) { professional }

    it "keeps the completed refund and stops before Essential" do
      expect(refund(ultimate, professional, essential)).to be(false)
      expect(calls.map(&:first)).to eq(%w[ch_Ultimate ch_Professional])
      expect(library).to eq([professional])
      expect(response.parsed_body.fetch("message")).to include("1 payment")
    end
  end

  context "when the processor returns a pending refund" do
    let(:status) { "pending" }

    it "holds credit and stops the chain until the refund settles" do
      expect(refund(ultimate, professional)).to be(false)
      expect(calls.size).to eq(1)
      expect(VersionUpgrade.payments_for(buyer:, purchase: professional)).to be_empty
      ultimate.refunds.sole.update!(status: "succeeded")
      expect(VersionUpgrade.payments_for(buyer:, purchase: professional)).to eq([essential, professional])
    end
  end
end
