require 'open3'
require 'tmpdir'
require 'yaml'

workflow_path = File.expand_path('../.github/workflows/dependabot-auto-merge.yml', __dir__)
workflow = YAML.safe_load(File.read(workflow_path))
predicate = workflow.fetch('jobs').fetch('eligibility').fetch('steps')
  .find { |step| step['id'] == 'policy' }.fetch('run')

patch = '{"updateType":"version-update:semver-patch"}'
minor = '{"updateType":"version-update:semver-minor"}'
major = '{"updateType":"version-update:semver-major"}'
unknown = '{"updateType":"version-update:semver-unknown"}'

fixtures = [
  ['patch', "[#{patch}]", 'true'],
  ['minor', "[#{minor}]", 'true'],
  ['patch and minor', "[#{patch},#{minor}]", 'true'],
  ['absent output', nil, 'false'],
  ['empty output', '', 'false'],
  ['whitespace only', " \n ", 'false'],
  ['malformed JSON', "[#{patch}", 'false'],
  ['multiple JSON values', "[#{patch}] [#{major}]", 'false'],
  ['nonstandard JSON constant', '[{"updateType":"version-update:semver-patch","other":NaN}]', 'false'],
  ['empty array', '[]', 'false'],
  ['object instead of array', patch, 'false'],
  ['null instead of array', 'null', 'false'],
  ['string instead of array', '"version-update:semver-patch"', 'false'],
  ['string entry', '["version-update:semver-patch"]', 'false'],
  ['null entry', "[#{patch},null]", 'false'],
  ['nested array entry', "[[#{patch}]]", 'false'],
  ['patch with absent updateType', "[#{patch},{}]", 'false'],
  ['patch with null updateType', "[#{patch},{\"updateType\":null}]", 'false'],
  ['empty updateType', '[{"updateType":""}]', 'false'],
  ['array updateType', '[{"updateType":["version-update:semver-patch"]}]', 'false'],
  ['boolean updateType', '[{"updateType":true}]', 'false'],
  ['duplicate updateType', '[{"updateType":"version-update:semver-major","updateType":"version-update:semver-patch"}]', 'false'],
  ['case mismatch', '[{"updateType":"version-update:semver-PATCH"}]', 'false'],
  ['major', "[#{major}]", 'false'],
  ['patch and major', "[#{patch},#{major}]", 'false'],
  ['unknown', "[#{unknown}]", 'false'],
  ['unknown and patch', "[#{unknown},#{patch}]", 'false'],
  ['shell-looking data', '[{"updateType":"$(exit 1)"}]', 'false'],
]

failures = 0

fixtures.each do |name, metadata, expected|
  Dir.mktmpdir do |dir|
    output = File.join(dir, 'output')
    File.write(output, '')
    env = { 'GITHUB_OUTPUT' => output, 'UPDATED_DEPENDENCIES_JSON' => metadata }
    stdout, stderr, status = Open3.capture3(env, 'bash', '-euo', 'pipefail', '-c', predicate, unsetenv_others: true)
    actual = File.read(output)
    if status.success? && actual == "eligible=#{expected}\n"
      puts "PASS #{name}"
    else
      warn "FAIL #{name}: expected eligible=#{expected}, got #{actual.inspect} (exit #{status.exitstatus})"
      warn stdout unless stdout.empty?
      warn stderr unless stderr.empty?
      failures += 1
    end
  end
end

abort "#{failures} of #{fixtures.size} eligibility fixtures failed" unless failures.zero?
puts "#{fixtures.size} eligibility fixtures passed"
