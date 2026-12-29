describe 'JIT compiler' do
  it 'is ZJIT, not the YJIT that Rails enables by default' do
    expect(RubyVM::ZJIT).to be_enabled
    expect(RubyVM::YJIT).to_not be_enabled
  end
end
