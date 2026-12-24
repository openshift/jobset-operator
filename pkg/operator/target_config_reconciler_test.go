package operator

import (
	"context"
	"testing"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	fakediscovery "k8s.io/client-go/discovery/fake"
	"k8s.io/client-go/kubernetes/fake"
	clienttesting "k8s.io/client-go/testing"
	"k8s.io/utils/clock"

	"sigs.k8s.io/yaml"

	"github.com/openshift/jobset-operator/bindata"
	"github.com/openshift/jobset-operator/pkg/operator/operatorclient"
	"github.com/openshift/library-go/pkg/operator/events"
	"github.com/openshift/library-go/pkg/operator/resource/resourceapply"
)

func TestManageNetworkPolicyOperandAllow(t *testing.T) {
	ctx := context.Background()
	kubeClient := fake.NewSimpleClientset()
	recorder := events.NewInMemoryRecorder("test", clock.RealClock{})
	testNamespace := "test-namespace"

	reconciler := &TargetConfigReconciler{
		kubeClient:        kubeClient,
		eventRecorder:     recorder,
		operatorNamespace: testNamespace,
		resourceCache:     resourceapply.NewResourceCache(),
	}

	ownerReference := metav1.OwnerReference{
		APIVersion: "operator.openshift.io/v1",
		Kind:       "JobSetOperator",
		Name:       operatorclient.OperatorConfigName,
		UID:        "test-uid",
	}

	netpol, modified, err := reconciler.manageNetworkPolicyOperandAllow(ctx, ownerReference)
	if err != nil {
		t.Fatalf("failed to apply network policy: %v", err)
	}
	if !modified {
		t.Fatal("expected modified=true on first apply")
	}
	if netpol.Name != "jobset-operand" {
		t.Errorf("expected name %q, got %q", "jobset-operand", netpol.Name)
	}
	if netpol.Namespace != testNamespace {
		t.Errorf("expected namespace %q, got %q", testNamespace, netpol.Namespace)
	}

	t.Run("second apply is idempotent", func(t *testing.T) {
		_, modified, err := reconciler.manageNetworkPolicyOperandAllow(ctx, ownerReference)
		if err != nil {
			t.Fatalf("second apply should not error, got: %v", err)
		}
		if modified {
			t.Error("expected modified=false on second apply (no changes)")
		}
	})
}

func TestIsWorkloadAwareSchedulingAPIAvailable(t *testing.T) {
	tests := []struct {
		name      string
		resources []*metav1.APIResourceList
		want      bool
	}{
		{
			name: "WAS APIs served",
			resources: []*metav1.APIResourceList{
				{
					GroupVersion: "scheduling.k8s.io/v1beta1",
					APIResources: []metav1.APIResource{
						{Name: "workloads", Kind: "Workload"},
						{Name: "workloads/status", Kind: "Workload"},
						{Name: "podgroups", Kind: "PodGroup"},
						{Name: "podgroups/status", Kind: "PodGroup"},
					},
				},
			},
			want: true,
		},
		{
			name:      "WAS API group not served",
			resources: nil,
			want:      false,
		},
		{
			name: "podgroups not served",
			resources: []*metav1.APIResourceList{
				{
					GroupVersion: "scheduling.k8s.io/v1beta1",
					APIResources: []metav1.APIResource{
						{Name: "workloads", Kind: "Workload"},
					},
				},
			},
			want: false,
		},
		{
			name: "workloads not served",
			resources: []*metav1.APIResourceList{
				{
					GroupVersion: "scheduling.k8s.io/v1beta1",
					APIResources: []metav1.APIResource{
						{Name: "podgroups", Kind: "PodGroup"},
					},
				},
			},
			want: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			fakeDiscovery := &fakediscovery.FakeDiscovery{
				Fake: &clienttesting.Fake{
					Resources: tt.resources,
				},
			}
			got, err := isWorkloadAwareSchedulingAPIAvailable(fakeDiscovery)
			if err != nil {
				t.Fatalf("expected no error, got: %v", err)
			}
			if got != tt.want {
				t.Errorf("expected %v, got %v", tt.want, got)
			}
		})
	}
}

func TestEnableWorkloadAwareSchedulingFeatureGate(t *testing.T) {
	b := MustReadConfigForTest()
	rendered, err := enableWorkloadAwareSchedulingFeatureGate(b)
	if err != nil {
		t.Fatalf("failed to enable feature gate: %v", err)
	}
	config := map[string]interface{}{}
	if err := yaml.Unmarshal(rendered, &config); err != nil {
		t.Fatalf("rendered config is not valid YAML: %v", err)
	}
	featureGates, ok := config["featureGates"].(map[string]interface{})
	if !ok {
		t.Fatalf("expected featureGates to be a map, got: %v", config["featureGates"])
	}
	if got, ok := featureGates["JobSetWorkloadAwareSchedulingAPI"]; !ok || got != true {
		t.Errorf("expected JobSetWorkloadAwareSchedulingAPI feature gate to be true, got: %v", featureGates)
	}
	// the rest of the configuration must be preserved
	if config["apiVersion"] != "config.jobset.x-k8s.io/v1alpha1" {
		t.Errorf("expected apiVersion to be preserved, got: %v", config["apiVersion"])
	}
	if config["kind"] != "Configuration" {
		t.Errorf("expected kind to be preserved, got: %v", config["kind"])
	}
	if _, ok := config["leaderElection"]; !ok {
		t.Errorf("expected leaderElection to be preserved in: %v", config)
	}
}

func TestManageConfigMapWorkloadAwareSchedulingFeatureGate(t *testing.T) {
	tests := []struct {
		name                              string
		workloadAwareSchedulingAPIEnabled bool
		wantFeatureGate                   bool
	}{
		{
			name:                              "feature gate enabled when WAS APIs are available",
			workloadAwareSchedulingAPIEnabled: true,
			wantFeatureGate:                   true,
		},
		{
			name:                              "feature gate disabled when WAS APIs are not available",
			workloadAwareSchedulingAPIEnabled: false,
			wantFeatureGate:                   false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			ctx := context.Background()
			kubeClient := fake.NewSimpleClientset()
			recorder := events.NewInMemoryRecorder("test", clock.RealClock{})
			testNamespace := "test-namespace"

			reconciler := &TargetConfigReconciler{
				kubeClient:        kubeClient,
				eventRecorder:     recorder,
				operatorNamespace: testNamespace,
				resourceCache:     resourceapply.NewResourceCache(),
			}

			ownerReference := metav1.OwnerReference{
				APIVersion: "operator.openshift.io/v1",
				Kind:       "JobSetOperator",
				Name:       operatorclient.OperatorConfigName,
				UID:        "test-uid",
			}

			configMap, _, err := reconciler.manageConfigMap(ctx, ownerReference, tt.workloadAwareSchedulingAPIEnabled)
			if err != nil {
				t.Fatalf("failed to apply configmap: %v", err)
			}

			operandConfig := map[string]interface{}{}
			if err := yaml.Unmarshal([]byte(configMap.Data["controller_manager_config.yaml"]), &operandConfig); err != nil {
				t.Fatalf("operand config is not valid YAML: %v", err)
			}
			featureGates, _ := operandConfig["featureGates"].(map[string]interface{})
			_, gotFeatureGate := featureGates["JobSetWorkloadAwareSchedulingAPI"]
			if gotFeatureGate != tt.wantFeatureGate {
				t.Errorf("expected JobSetWorkloadAwareSchedulingAPI present=%v, got featureGates=%v", tt.wantFeatureGate, featureGates)
			}
		})
	}
}

func MustReadConfigForTest() []byte {
	return bindata.MustAsset("assets/jobset-controller-config/config.yaml")
}
