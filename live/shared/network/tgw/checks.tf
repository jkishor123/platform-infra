check "tgw_is_shared" {
  assert {
    condition     = var.ram_share_enabled
    error_message = "ram_share_enabled is OFF: no other account can attach a VPC to this Transit Gateway. Only acceptable for emulator runs."
  }
}
