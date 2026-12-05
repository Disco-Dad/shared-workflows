require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'yaml'

workflow_path = File.expand_path('../.github/workflows/dependabot-auto-merge.yml', __dir__)
workflow = YAML.safe_load(File.read(workflow_path))
jobs = workflow.fetch('jobs')
eligibility = jobs.fetch('eligibility')
policy = eligibility.fetch('steps').find { |step| step['id'] == 'policy' }
source = eligibility.fetch('steps').find { |step| step['id'] == 'source' }
merge_job = jobs.fetch('auto-merge')
merge = merge_job.fetch('steps').find { |step| step['name'] == 'Enable auto-merge for the verified revision' }

# Pin the required conjunctions. actionlint validates the Actions expressions.
# Psych reads an unquoted YAML 1.1 "on" key as true.
abort 'Expected a reusable workflow only' unless workflow.fetch('on') { workflow.fetch(true) } == { 'workflow_call' => nil }

def check_guard(name, expression, expected_clauses)
  actual = expression.split('&&').map { |clause| clause.split.join(' ') }.sort
  expected = expected_clauses.lines.map(&:strip).sort
  abort "FAIL #{name}: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected

  puts "PASS #{name}"
end

check_guard('eligibility job guard', eligibility.fetch('if'), <<~GUARD)
  github.event_name == 'pull_request_target'
  contains(fromJSON('["opened", "reopened", "synchronize"]'), github.event.action)
  github.event.pull_request.user.login == 'dependabot[bot]'
  github.event.pull_request.base.repo.full_name == github.repository
  github.event.pull_request.base.ref == github.event.repository.default_branch
  github.event.pull_request.head.repo.full_name == github.repository
  github.event.pull_request.state == 'open'
  !github.event.pull_request.draft
GUARD

check_guard('merge job guard', merge_job.fetch('if'), <<~GUARD)
  needs.eligibility.result == 'success'
  needs.eligibility.outputs.eligible == 'true'
GUARD

metadata = eligibility.fetch('steps').find { |step| step['id'] == 'metadata' }
[metadata, policy].each do |step|
  check_guard("#{step.fetch('id')} step guard", step.fetch('if'), "steps.source.outputs.verified == 'true'")
end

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
    stdout, stderr, status = Open3.capture3(env, 'bash', '-euo', 'pipefail', '-c', policy.fetch('run'), unsetenv_others: true)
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

def check_gh_step(step, fixtures, env, api_call)
  fixtures.each do |name, response, expectations|
    expectations ||= {}
    File.write(env.fetch('GITHUB_OUTPUT'), '')
    File.write(env.fetch('GH_CALLS'), '')
    api_status = expectations.fetch(:exit_status, 0)
    vars = env.merge('API_RESPONSE' => JSON.generate(response), 'API_STATUS' => api_status.to_s)
    stdout, stderr, status = Open3.capture3(vars, 'bash', '-euo', 'pipefail', '-c', step.fetch('run'), unsetenv_others: true)
    calls = File.readlines(env.fetch('GH_CALLS')).map { |line| JSON.parse(line) }
    actual = { exit_status: status.exitstatus, output: File.read(env.fetch('GITHUB_OUTPUT')), calls: calls }
    expected = { exit_status: api_status, output: '', calls: [api_call] }.merge(expectations)
    abort "FAIL #{name}: expected #{expected.inspect}, got #{actual.inspect}\n#{stdout}#{stderr}" unless actual == expected

    puts "PASS #{name}"
  end
end

repo = 'example/repo'
number = '42'
base = 'release'
head = 'a' * 40
changed_head = 'b' * 40
commit = { sha: head, author: { login: 'dependabot[bot]' }, commit: { verification: { verified: true } } }
other_commit = commit.merge(sha: changed_head)
current_pr = { base: { ref: base, repo: { default_branch: base } }, head: { sha: head }, state: 'open', draft: false }
merge_call = ['pr', 'merge', number, '--repo', repo, '--auto', '--squash', '--match-head-commit', head]

source_fixtures = [
  ['source accepts a single verified Dependabot commit at the event head', [commit], { output: "verified=true\n" }],
  ['source rejects two commits', [commit, other_commit]],
  ['source rejects a different head', [other_commit]],
  ['source rejects an unverified commit', [commit.merge(commit: { verification: { verified: false } })]],
  ['source rejects a different author', [commit.merge(author: { login: 'contributor' })]],
  ['source rejects a missing author', [commit.merge(author: nil)]],
  ['source rejects an empty commit list', []],
  ['source rejects an unexpected response type', commit],
  ['source fails when the API read fails', [commit], { exit_status: 1 }],
]

source_api_call = ['api', "repos/#{repo}/pulls/#{number}/commits?per_page=2"]
merge_api_call = ['api', "repos/#{repo}/pulls/#{number}"]
merge_fixtures = [
  ['merge requests auto-merge for the exact revision of an open PR', current_pr, { calls: [merge_api_call, merge_call] }],
  ['merge rejects a changed head', current_pr.merge(head: { sha: changed_head })],
  ['merge rejects a changed base', current_pr.merge(base: { ref: 'other', repo: { default_branch: base } })],
  ['merge rejects a base that is no longer the default branch', current_pr.merge(base: { ref: base, repo: { default_branch: 'other' } })],
  ['merge rejects a draft PR', current_pr.merge(draft: true)],
  ['merge rejects a closed PR', current_pr.merge(state: 'closed')],
  ['merge fails when the API read fails', current_pr, { exit_status: 1 }],
]

Dir.mktmpdir do |dir|
  gh = File.join(dir, 'gh')
  File.write(gh, <<~RUBY)
    #!#{RbConfig.ruby}
    require 'json'

    File.open(ENV.fetch('GH_CALLS'), 'a') { |log| log.puts JSON.generate(ARGV) }
    case ARGV.first(2)
    when ['api', 'repos/#{repo}/pulls/#{number}/commits?per_page=2'], ['api', 'repos/#{repo}/pulls/#{number}']
      puts ENV.fetch('API_RESPONSE')
      exit Integer(ENV.fetch('API_STATUS'))
    when ['pr', 'merge']
      exit 0
    else
      exit 99
    end
  RUBY
  File.chmod(0o700, gh)

  # Run the workflow's shell with a fresh environment and a recording gh stub.
  env = {
    'PATH' => "#{dir}:#{ENV.fetch('PATH')}",
    'GH_CALLS' => File.join(dir, 'gh-calls'),
    'GITHUB_OUTPUT' => File.join(dir, 'output'),
    'GITHUB_REPOSITORY' => repo,
    'PR_NUMBER' => number,
    'BASE_REF' => base,
    'HEAD_SHA' => head,
  }
  check_gh_step(source, source_fixtures, env, source_api_call)
  check_gh_step(merge, merge_fixtures, env, merge_api_call)
end
