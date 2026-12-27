#!/usr/bin/env python3
"""Install low-impact early-boot, clock and PPE handoff probes for SBE1V1K.

This script is intentionally build-time only.  It modifies the already prepared
7.3.10 build tree after target/linux/prepare, adding pr_info()/dev_info()
markers around existing driver probe steps.  It does not change driver logic.
"""

from __future__ import annotations

import sys
from pathlib import Path

PREFIX = "SBE1V1K_DIAG"
MODE = "diagnostic_probes"
BOOTARGS = "earlycon console=ttyMSM0,115200n8 loglevel=8 ignore_loglevel initcall_debug"

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
LOG_DIR = ROOT / "logs"
LOG_DIR.mkdir(parents=True, exist_ok=True)
REPORT = []


def fail(message: str) -> None:
    print(f"ERROR: {message}", flush=True)
    raise SystemExit(1)


def note(message: str) -> None:
    print(message, flush=True)
    REPORT.append(message)


def find_single(pattern: str, what: str) -> Path:
    matches = sorted(ROOT.glob(pattern))
    if len(matches) != 1:
        fail(f"{what}: expected one match for {pattern!r}, got {len(matches)}: {matches}")
    return matches[0]


def replace_once(text: str, old: str, new: str, label: str) -> str:
    count = text.count(old)
    if count != 1:
        fail(f"{label}: expected exactly one anchor occurrence, found {count}: {old[:100]!r}")
    return text.replace(old, new, 1)


def add_entry(text: str, anchor: str, message: str, label: str) -> str:
    """Insert an entry marker immediately before the first executable statement."""
    count = text.count(anchor)
    if count != 1:
        fail(f"{label}: expected one declaration-block anchor, found {count}: {anchor[:100]!r}")
    return text.replace(anchor, f'\tpr_info("{PREFIX}: {message}\\n");\n' + anchor, 1)


def add_after(text: str, anchor: str, line: str, label: str) -> str:
    count = text.count(anchor)
    if count != 1:
        fail(f"{label}: expected one anchor occurrence, found {count}: {anchor!r}")
    return text.replace(anchor, anchor + line, 1)


def patch_file(path: Path, transform, label: str) -> None:
    if not path.exists():
        fail(f"{label}: missing {path}")
    text = path.read_text(encoding="utf-8")
    if PREFIX in text:
        note(f"SKIP (already instrumented): {path.relative_to(ROOT)}")
        return
    updated = transform(text)
    if PREFIX not in updated:
        fail(f"{label}: no diagnostic marker was inserted in {path}")
    path.write_text(updated, encoding="utf-8")
    note(f"PATCHED: {path.relative_to(ROOT)}")


def patch_gcc(text: str) -> str:
    old = (
        "static int gcc_ipq9574_probe(struct platform_device *pdev)\n"
        "{\n"
        "\treturn qcom_cc_probe(pdev, &gcc_ipq9574_desc);\n"
        "}\n"
    )
    new = (
        "static int gcc_ipq9574_probe(struct platform_device *pdev)\n"
        "{\n"
        "\tint ret;\n\n"
        f'\tpr_info("{PREFIX}: gcc probe enter\\n");\n'
        "\tret = qcom_cc_probe(pdev, &gcc_ipq9574_desc);\n"
        f'\tpr_info("{PREFIX}: gcc probe ret=%d\\n", ret);\n'
        "\treturn ret;\n"
        "}\n"
    )
    return replace_once(text, old, new, "gcc-ipq9574")


def patch_apss(text: str) -> str:
    text = add_entry(
        text,
        "\tbase = devm_platform_ioremap_resource(pdev, 0);\n",
        "apss_pll probe enter",
        "apss-ipq-pll",
    )
    text = add_after(
        text,
        "\tbase = devm_platform_ioremap_resource(pdev, 0);\n",
        f'\tpr_info("{PREFIX}: apss_pll ioremap %s\\n", IS_ERR(base) ? "failed" : "ok");\n',
        "apss-ipq-pll base",
    )
    text = add_after(
        text,
        "\tregmap = devm_regmap_init_mmio(dev, base, &ipq_pll_regmap_config);\n",
        f'\tpr_info("{PREFIX}: apss_pll regmap %s\\n", IS_ERR(regmap) ? "failed" : "ok");\n',
        "apss-ipq-pll regmap",
    )
    text = add_after(
        text,
        "\tdata = of_device_get_match_data(&pdev->dev);\n",
        f'\tpr_info("{PREFIX}: apss_pll match_data %s\\n", data ? "ok" : "missing");\n',
        "apss-ipq-pll match",
    )
    text = add_after(
        text,
        "\t\tclk_stromer_pll_configure(data->pll, regmap, data->pll_config);\n",
        f'\tpr_info("{PREFIX}: apss_pll configured\\n");\n',
        "apss-ipq-pll configure",
    )
    text = add_after(
        text,
        "\tret = devm_clk_register_regmap(dev, &data->pll->clkr);\n",
        f'\tpr_info("{PREFIX}: apss_pll clk_register ret=%d\\n", ret);\n',
        "apss-ipq-pll register",
    )
    text = replace_once(
        text,
        "\treturn devm_of_clk_add_hw_provider(dev, of_clk_hw_simple_get,\n"
        "\t\t\t\t\t   &data->pll->clkr.hw);\n",
        "\tret = devm_of_clk_add_hw_provider(dev, of_clk_hw_simple_get,\n"
        "\t\t\t\t\t  &data->pll->clkr.hw);\n"
        f'\tpr_info("{PREFIX}: apss_pll provider ret=%d\\n", ret);\n'
        "\treturn ret;\n",
        "apss-ipq-pll provider",
    )
    return text


def patch_cmn(text: str) -> str:
    text = add_entry(
        text,
        "\tret = devm_pm_runtime_enable(dev);\n",
        "cmn_pll probe enter",
        "ipq-cmn-pll",
    )
    for anchor, label in [
        ("\tret = devm_pm_runtime_enable(dev);\n", "runtime_enable"),
        ("\tret = devm_pm_clk_create(dev);\n", "pm_clk_create"),
        ('\tret = pm_clk_add(dev, "ahb");\n', "pm_clk_add_ahb"),
        ('\tret = pm_clk_add(dev, "sys");\n', "pm_clk_add_sys"),
        ("\tret = pm_runtime_resume_and_get(dev);\n", "runtime_resume"),
        ("\tret = ipq_cmn_pll_register_clks(pdev);\n", "register_clks"),
    ]:
        text = add_after(
            text,
            anchor,
            f'\tpr_info("{PREFIX}: cmn_pll {label} ret=%d\\n", ret);\n',
            f"ipq-cmn-pll {label}",
        )
    return text


def patch_nsscc(text: str) -> str:
    text = add_entry(
        text,
        "\tret = devm_pm_runtime_enable(&pdev->dev);\n",
        "nsscc probe enter",
        "nsscc-ipq9574",
    )
    for anchor, label in [
        ("\tret = devm_pm_runtime_enable(&pdev->dev);\n", "runtime_enable"),
        ("\tret = devm_pm_clk_create(&pdev->dev);\n", "pm_clk_create"),
        ('\tret = pm_clk_add(&pdev->dev, "bus");\n', "pm_clk_add_bus"),
        ('\tret = pm_clk_add(&pdev->dev, "nssnoc");\n', "pm_clk_add_nssnoc"),
        ('\tret = pm_clk_add(&pdev->dev, "snoc");\n', "pm_clk_add_snoc"),
        ('\tret = pm_clk_add(&pdev->dev, "snoc_1");\n', "pm_clk_add_snoc_1"),
        ("\tret = pm_runtime_resume_and_get(&pdev->dev);\n", "runtime_resume"),
        ("\tret = qcom_cc_really_probe(&pdev->dev, &nss_cc_ipq9574_desc, regmap);\n",
         "really_probe"),
    ]:
        text = add_after(
            text,
            anchor,
            f'\tpr_info("{PREFIX}: nsscc {label} ret=%d\\n", ret);\n',
            f"nsscc-ipq9574 {label}",
        )
    text = add_after(
        text,
        "\tregmap = qcom_cc_map(pdev, &nss_cc_ipq9574_desc);\n",
        f'\tpr_info("{PREFIX}: nsscc map %s\\n", IS_ERR(regmap) ? "failed" : "ok");\n',
        "nsscc-ipq9574 map",
    )
    text = add_after(
        text,
        "\tclk_alpha_pll_configure(&ubi32_pll_main, regmap, &ubi32_pll_config);\n",
        f'\tpr_info("{PREFIX}: nsscc ubi32 pll configured\\n");\n',
        "nsscc-ipq9574 pll",
    )
    return text


def patch_wdt(text: str) -> str:
    text = add_entry(
        text,
        "\tdata = of_device_get_match_data(dev);\n",
        "qcom_wdt probe enter",
        "qcom-wdt",
    )
    text = add_after(
        text,
        "\tclk = devm_clk_get_enabled(dev, NULL);\n",
        f'\tpr_info("{PREFIX}: qcom_wdt input_clk %s\\n", IS_ERR(clk) ? "failed" : "ok");\n',
        "qcom-wdt clk",
    )
    text = add_after(
        text,
        "\twdt->rate = clk_get_rate(clk);\n",
        f'\tpr_info("{PREFIX}: qcom_wdt rate=%lu\\n", wdt->rate);\n',
        "qcom-wdt rate",
    )
    text = add_after(
        text,
        "\tret = devm_watchdog_register_device(dev, &wdt->wdd);\n",
        f'\tpr_info("{PREFIX}: qcom_wdt register ret=%d\\n", ret);\n',
        "qcom-wdt register",
    )
    text = add_after(
        text,
        "\tplatform_set_drvdata(pdev, wdt);\n",
        f'\tpr_info("{PREFIX}: qcom_wdt probe done\\n");\n',
        "qcom-wdt done",
    )
    return text


def patch_ppe(text: str) -> str:
    text = add_entry(
        text,
        "\tfor (i = 0; i < ppe_dev->num_icc_paths; i++) {\n",
        "ppe_clock_reset enter",
        "ppe.c",
    )
    text = add_entry(
        text,
        "\tnum_icc = ARRAY_SIZE(ppe_icc_data);\n",
        "qcom_ppe_probe enter",
        "ppe.c",
    )

    for anchor, label in [
        ("\tret = devm_of_icc_bulk_get(dev, ppe_dev->num_icc_paths,\n\t\t\t\t   ppe_dev->icc_paths);\n",
         "icc_get"),
        ("\tret = icc_bulk_set_bw(ppe_dev->num_icc_paths, ppe_dev->icc_paths);\n", "icc_bw"),
        ("\tret = clk_set_rate(clk, ppe_rate);\n", "clk_set_rate"),
        ("\tret = devm_clk_bulk_get_all_enabled(dev, &clks);\n", "clk_bulk_get"),
        ("\tret = reset_control_assert(rstc);\n", "reset_assert"),
    ]:
        text = add_after(
            text,
            anchor,
            f'\tpr_info("{PREFIX}: ppe_clock_reset {label} ret=%d\\n", ret);\n',
            f"ppe.c {label}",
        )
    text = add_after(
        text,
        "\tclk = devm_clk_get(dev, \"ppe\");\n",
        f'\tpr_info("{PREFIX}: ppe_clock_reset get_ppe_clk %s\\n", IS_ERR(clk) ? "failed" : "ok");\n',
        "ppe.c get clk",
    )
    text = add_after(
        text,
        "\trstc = devm_reset_control_get_exclusive(dev, NULL);\n",
        f'\tpr_info("{PREFIX}: ppe_clock_reset get_reset %s\\n", IS_ERR(rstc) ? "failed" : "ok");\n',
        "ppe.c get reset",
    )
    text = add_after(
        text,
        "\tusleep_range(10000, 11000);\n",
        f'\tpr_info("{PREFIX}: ppe_clock_reset asserted, deasserting\\n");\n',
        "ppe.c deassert",
    )
    text = replace_once(
        text,
        "\treturn reset_control_deassert(rstc);\n",
        "\tret = reset_control_deassert(rstc);\n"
        f'\tpr_info("{PREFIX}: ppe_clock_reset deassert ret=%d\\n", ret);\n'
        "\treturn ret;\n",
        "ppe.c return deassert",
    )

    for anchor, label in [
        ("\tret = ppe_clock_init_and_reset(ppe_dev);\n", "clock_reset"),
        ("\tret = ppe_hw_config(ppe_dev);\n", "hw_config"),
        ("\tret = edma_setup(ppe_dev);\n", "edma_setup"),
        ("\tret = ppe_port_mac_init(ppe_dev);\n", "port_mac_init"),
    ]:
        text = add_after(
            text,
            anchor,
            f'\tpr_info("{PREFIX}: qcom_ppe_probe {label} ret=%d\\n", ret);\n',
            f"ppe.c probe {label}",
        )
    text = add_after(
        text,
        "\tppe_debugfs_setup(ppe_dev);\n",
        f'\tpr_info("{PREFIX}: qcom_ppe_probe debugfs_setup done, probe success\\n");\n',
        "ppe.c probe done",
    )
    return text


def patch_ppe_config(text: str) -> str:
    text = add_entry(
        text,
        "\tret = ppe_config_bm(ppe_dev);\n",
        "ppe_hw_config enter",
        "ppe_config.c",
    )
    for anchor, label in [
        ("\tret = ppe_config_bm(ppe_dev);\n", "bm"),
        ("\tret = ppe_config_qm(ppe_dev);\n", "qm"),
        ("\tret = ppe_config_scheduler(ppe_dev);\n", "scheduler"),
        ("\tret = ppe_queue_dest_init(ppe_dev);\n", "queue_dest"),
        ("\tret = ppe_servcode_init(ppe_dev);\n", "servcode"),
        ("\tret = ppe_port_config_init(ppe_dev);\n", "port_config"),
        ("\tret = ppe_rss_hash_init(ppe_dev);\n", "rss_hash"),
        ("\tret = ppe_queues_to_ring_init(ppe_dev);\n", "queues_to_ring"),
    ]:
        text = add_after(
            text,
            anchor,
            f'\tdev_info(ppe_dev->dev, "{PREFIX}: ppe_hw_config {label} ret=%d\\n", ret);\n',
            f"ppe_config.c {label}",
        )
    text = replace_once(
        text,
        "\treturn ppe_bridge_init(ppe_dev);\n",
        "\tret = ppe_bridge_init(ppe_dev);\n"
        f'\tdev_info(ppe_dev->dev, "{PREFIX}: ppe_hw_config bridge ret=%d\\n", ret);\n'
        "\treturn ret;\n",
        "ppe_config.c bridge",
    )
    return text


def patch_edma(text: str) -> str:
    text = add_entry(
        text,
        "\tedma_ctx = devm_kzalloc(dev, sizeof(*edma_ctx), GFP_KERNEL);\n",
        "edma_setup enter",
        "edma.c",
    )
    for anchor, label in [
        ("\tret = edma_clock_configure();\n", "clock_configure"),
        ("\tret = edma_hw_configure();\n", "hw_configure"),
        ("\tret = edma_irq_configure();\n", "irq_configure"),
    ]:
        text = add_after(
            text,
            anchor,
            f'\tpr_info("{PREFIX}: edma_setup {label} ret=%d\\n", ret);\n',
            f"edma.c {label}",
        )
    text = add_after(
        text,
        '\tdev_info(dev, "EDMA configuration successful\\n");\n',
        f'\tpr_info("{PREFIX}: edma_setup success\\n");\n',
        "edma.c done",
    )
    return text


def patch_edma_port(text: str) -> str:
    text = add_after(
        text,
        "\tu8 *maddr;\n",
        f'\tpr_info("{PREFIX}: edma_port_setup enter port=%d\\n", port_id);\n',
        "edma_port.c entry",
    )
    text = add_after(
        text,
        "\tnetdev = alloc_netdev_mqs(sizeof(struct edma_port_priv),\n"
        "\t\t\t\t  name, assign_type,\n"
        "\t\t\t\t  ether_setup,\n"
        "\t\t\t\t  EDMA_NETDEV_QUEUE_NUM, EDMA_NETDEV_QUEUE_NUM);\n",
        f'\tpr_info("{PREFIX}: edma_port_setup port=%d alloc_netdev=%s\\n", port_id, netdev ? "ok" : "failed");\n',
        "edma_port.c alloc",
    )
    text = add_after(
        text,
        "\tret = edma_port_stats_alloc(netdev);\n",
        f'\tpr_info("{PREFIX}: edma_port_setup port=%d stats_alloc ret=%d\\n", port_id, ret);\n',
        "edma_port.c stats",
    )
    text = add_after(
        text,
        "\tedma_port_configure(netdev);\n",
        f'\tpr_info("{PREFIX}: edma_port_setup port=%d port_configure done\\n", port_id);\n',
        "edma_port.c configure",
    )
    text = add_after(
        text,
        "\tret = ppe_port_phylink_setup(port, netdev);\n",
        f'\tpr_info("{PREFIX}: edma_port_setup port=%d phylink ret=%d\\n", port_id, ret);\n',
        "edma_port.c phylink",
    )
    text = add_after(
        text,
        "\tret = register_netdev(netdev);\n",
        f'\tpr_info("{PREFIX}: edma_port_setup port=%d register_netdev ret=%d\\n", port_id, ret);\n',
        "edma_port.c register",
    )
    text = add_after(
        text,
        '\tnetdev_dbg(netdev, "Setup EDMA port%d done\\n", port_id);\n',
        f'\tpr_info("{PREFIX}: edma_port_setup port=%d done\\n", port_id);\n',
        "edma_port.c done",
    )
    return text


def configure_cmdline() -> None:
    config = ROOT / "target/linux/qualcommbe/config-7.3"
    if not config.exists():
        fail(f"kernel target config missing: {config}")
    lines = config.read_text(encoding="utf-8").splitlines()
    if any(line.startswith("CONFIG_CMDLINE=") for line in lines) or any(
        line.startswith("CONFIG_CMDLINE_FROM_BOOTLOADER=") for line in lines
    ):
        note("SKIP (kernel CMDLINE already configured): target/linux/qualcommbe/config-7.3")
        return
    with config.open("a", encoding="utf-8") as f:
        f.write("\n# SBE1V1K diagnostic fallback kernel command line\n")
        f.write(f'CONFIG_CMDLINE="{BOOTARGS}"\n')
        f.write("CONFIG_CMDLINE_FROM_BOOTLOADER=y\n")
    note(f"PATCHED: {config.relative_to(ROOT)} (fallback CONFIG_CMDLINE)")
    note(f"FALLBACK_CMDLINE: {BOOTARGS}")


def main() -> None:
    linux = find_single("build_dir/target-*/linux-qualcommbe_ipq95xx/linux-7.3.10", "kernel tree")
    note(f"Linux tree: {linux.relative_to(ROOT)}")

    patch_file(linux / "drivers/clk/qcom/gcc-ipq9574.c", patch_gcc, "gcc-ipq9574")
    patch_file(linux / "drivers/clk/qcom/apss-ipq-pll.c", patch_apss, "apss-ipq-pll")
    patch_file(linux / "drivers/clk/qcom/ipq-cmn-pll.c", patch_cmn, "ipq-cmn-pll")
    patch_file(linux / "drivers/clk/qcom/nsscc-ipq9574.c", patch_nsscc, "nsscc-ipq9574")
    patch_file(linux / "drivers/watchdog/qcom-wdt.c", patch_wdt, "qcom-wdt")
    patch_file(linux / "drivers/net/ethernet/qualcomm/ppe/ppe.c", patch_ppe, "ppe.c")
    patch_file(linux / "drivers/net/ethernet/qualcomm/ppe/ppe_config.c", patch_ppe_config,
               "ppe_config.c")
    patch_file(linux / "drivers/net/ethernet/qualcomm/ppe/edma.c", patch_edma, "edma.c")
    patch_file(linux / "drivers/net/ethernet/qualcomm/ppe/edma_port.c", patch_edma_port,
               "edma_port.c")

    configure_cmdline()

    note("Diagnostic probe installation completed.")
    (LOG_DIR / "diag-probes.txt").write_text("\n".join(REPORT) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
