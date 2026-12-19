# Renders the SCP catalog with default inputs so scripts/tests/test_scp_sim.py can evaluate the REAL generated JSON.
module "catalog" {
  source = "../../modules/org/scp-catalog"
}

output "policies" {
  value = module.catalog.policies
}
