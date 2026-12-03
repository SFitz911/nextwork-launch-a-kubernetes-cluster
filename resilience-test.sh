#!/usr/bin/env bash
# Secret mission (local): kill a worker node and watch Kubernetes heal the workload.
set -euo pipefail
kubectl wait --for=condition=Ready nodes --all --timeout=180s
cat <<'YAML' | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata: {name: resilience-demo}
spec:
  replicas: 6
  selector: {matchLabels: {app: resilience-demo}}
  template:
    metadata: {labels: {app: resilience-demo}}
    spec:
      topologySpreadConstraints:   # spread pods evenly across worker nodes
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector: {matchLabels: {app: resilience-demo}}
      containers:
        - name: pause
          image: registry.k8s.io/pause:3.9
YAML
kubectl rollout status deploy/resilience-demo --timeout=180s
echo "Pods per node before:"; kubectl get pods -l app=resilience-demo -o wide --no-headers | awk '{print $7}' | sort | uniq -c
VICTIM=$(kubectl get pods -l app=resilience-demo -o jsonpath='{.items[0].spec.nodeName}')
echo "Stopping node $VICTIM ..."
docker stop "$VICTIM" >/dev/null
for i in $(seq 60); do
  st=$(kubectl get node "$VICTIM" --no-headers | awk '{print $2}'); [ "$st" = "NotReady" ] && break; sleep 2; done
echo "Node status: $(kubectl get node "$VICTIM" --no-headers | awk '{print $2}')"
# Speed up eviction (default toleration is 300s): force-delete pods stuck on the dead node.
kubectl get pods -l app=resilience-demo -o wide --no-headers | awk -v n="$VICTIM" '$7==n{print $1}' | xargs -r kubectl delete pod --grace-period=0 --force >/dev/null 2>&1 || true
kubectl rollout status deploy/resilience-demo --timeout=180s
ready=$(kubectl get deploy resilience-demo -o jsonpath='{.status.readyReplicas}')
on_victim=$(kubectl get pods -l app=resilience-demo -o wide --no-headers | awk -v n="$VICTIM" '$7==n && $3=="Running"' | wc -l)
echo "Pods per node after:"; kubectl get pods -l app=resilience-demo -o wide --no-headers | awk '$3=="Running"{print $7}' | sort | uniq -c
docker start "$VICTIM" >/dev/null
kubectl delete deploy resilience-demo >/dev/null
for i in $(seq 90); do [ "$(kubectl get node "$VICTIM" --no-headers | awk '{print $2}')" = "Ready" ] && break; sleep 2; done
if [ "$ready" = "6" ] && [ "$on_victim" = "0" ]; then echo "PASS: 6/6 replicas running on surviving nodes; $VICTIM after restart: $(kubectl get node "$VICTIM" --no-headers | awk '{print $2}')"; else echo "FAIL ready=$ready on_victim=$on_victim"; exit 1; fi
