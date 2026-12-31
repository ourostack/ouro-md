# push and print the newest run's output
cd ~/orca/workspaces/ouro-md/ouro-md-521-probe-r28220
git add -A && git commit -q --no-verify --allow-empty -m "Probe for #521, never merged" && git push -q -f origin HEAD:probe/521-paste
sha=$(git rev-parse HEAD)
for i in $(seq 100); do id=$(gh run list -R ourostack/ouro-md --commit $sha -L 1 --json databaseId -q '.[0].databaseId'); [ -n "$id" ] && break; sleep 6; done
while [ "$(gh run view $id -R ourostack/ouro-md --json status -q .status)" != completed ]; do sleep 12; done
echo "run $id $(gh run view $id -R ourostack/ouro-md --json conclusion -q .conclusion)"
job=$(gh run view $id -R ourostack/ouro-md --json jobs -q '.jobs[0].databaseId')
gh api --allow-escape-sequences repos/ourostack/ouro-md/actions/jobs/$job/logs | cut -c30- | sed -n '/Run bash probe\/run.sh/,/Post job cleanup/p' > ${1:-/tmp/p521-r28220.txt}
