.PHONY: check
check: lint test

.PHONY: test
test:
	bats test/

.PHONY: lint
lint:
	shellcheck ssm-fwd-exec.sh test/stub/aws.sh
	shellcheck -s bash test/*.bats
