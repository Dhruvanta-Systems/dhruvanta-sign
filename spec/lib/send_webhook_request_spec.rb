# frozen_string_literal: true

require 'rails_helper'

describe SendWebhookRequest, :multitenant do
  let(:webhook_url) { create(:webhook_url, url: 'https://hooks.example.test/in') }

  def deliver
    described_class.call(webhook_url, event_uuid: nil, event_type: 'form.completed', record: nil, data: {})
  end

  it 'refuses a hosted webhook whose host resolves to a private address and sends nothing' do
    allow(DownloadUtils).to receive(:resolve).and_return(['10.0.0.5'])
    stub_request(:post, webhook_url.url).to_return(status: 200)

    expect { deliver }.to raise_error(described_class::LocalhostError)
    expect(WebMock).not_to have_requested(:post, webhook_url.url)
  end

  it 'delivers a hosted webhook to the vetted address' do
    allow(DownloadUtils).to receive(:resolve).and_return(['93.184.216.34'])
    stub_request(:post, webhook_url.url).to_return(status: 200)
    pinned = []
    allow_any_instance_of(Net::HTTP).to receive(:ipaddr=) { |_, value| pinned << value } # rubocop:disable RSpec/AnyInstance

    deliver

    expect(WebMock).to have_requested(:post, webhook_url.url)
    expect(pinned).to eq(['93.184.216.34'])
  end

  it 'leaves a self-hosted installation free to deliver to its own network' do
    allow(Docuseal).to receive(:multitenant?).and_return(false)
    private_url = create(:webhook_url, url: 'https://10.0.0.5/in')
    stub_request(:post, private_url.url).to_return(status: 200)

    described_class.call(private_url, event_uuid: nil, event_type: 'form.completed', record: nil, data: {})

    expect(WebMock).to have_requested(:post, private_url.url)
  end
end
