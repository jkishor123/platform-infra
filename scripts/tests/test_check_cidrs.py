import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from check_cidrs import validate, account_names, load_registry
import json

ROOT = Path(__file__).resolve().parents[2]
OK = {"vpcs": {"a": {"cidr": "10.0.0.0/16", "env": "prod"}, "b": {"cidr": "10.16.0.0/16", "env": "non-prod"}}}


def reg(**vpcs):
    return {"vpcs": vpcs}


class T(unittest.TestCase):
    def test_valid(self):
        self.assertEqual(validate(OK), [])

    def test_committed_registry_is_valid_and_matches_accounts(self):
        r = load_registry((ROOT / "network/cidr-registry.json").read_text())
        self.assertEqual(validate(r, account_names(ROOT)), [])
        self.assertGreaterEqual(len(account_names(ROOT)), 6)

    def test_overlap_detected(self):
        e = validate(reg(a={"cidr": "10.16.0.0/16", "env": "non-prod"}, b={"cidr": "10.16.0.0/16", "env": "non-prod"}))
        self.assertTrue(any("overlaps" in x for x in e))

    def test_wrong_size(self):
        self.assertTrue(any("/16" in x for x in validate(reg(a={"cidr": "10.0.0.0/20", "env": "prod"}))))

    def test_outside_ten_slash_8(self):
        self.assertTrue(any("outside 10.0.0.0/8" in x for x in validate(reg(a={"cidr": "172.16.0.0/16", "env": "prod"}))))

    def test_env_range_enforced_both_ways(self):
        self.assertTrue(any("range" in x for x in validate(reg(a={"cidr": "10.16.0.0/16", "env": "prod"}))))
        self.assertTrue(any("range" in x for x in validate(reg(a={"cidr": "10.0.0.0/16", "env": "non-prod"}))))

    def test_reserved_range_rejected(self):
        self.assertTrue(any("range" in x for x in validate(reg(a={"cidr": "10.64.0.0/16", "env": "non-prod"}))))

    def test_unknown_env_and_garbage(self):
        self.assertTrue(validate(reg(a={"cidr": "10.0.0.0/16", "env": "dev"})))
        self.assertTrue(validate(reg(a={"cidr": "not-a-cidr", "env": "prod"})))
        self.assertTrue(validate({"vpcs": {}}))

    def test_host_bits_rejected(self):
        self.assertTrue(validate(reg(a={"cidr": "10.0.1.0/16", "env": "prod"})))

    def test_name_must_be_an_account(self):
        self.assertTrue(any("no account" in x for x in validate(OK, {"a": "prod"})))

    def test_vpc_env_must_match_the_account_environment(self):
        e = validate(OK, {"a": "sandbox", "b": "sandbox"})
        self.assertTrue(any("does not match" in x for x in e))
        self.assertEqual(validate(OK, {"a": "prod", "b": "staging"}), [])

    def test_duplicate_keys_are_rejected(self):
        with self.assertRaises(ValueError):
            load_registry('{"vpcs": {"a": {"cidr": "10.0.0.0/16", "env": "prod"}, "a": {"cidr": "10.1.0.0/16", "env": "prod"}}}')


if __name__ == "__main__":
    unittest.main()
