"""生成应用内置的水文气象术语表 app/assets/content/glossary.json。

来源：
  * hub/hydrospeak_hub/resources/glossary/*.csv（源自 LitDesk 的分主题术语表：中文术语 + 英文别名）；
  * 本文件里的 CURATED：容易被通用词典译错的多义词和常用术语，附中文提示。
用法：python tools/build_glossary.py
"""
import csv
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "hub" / "hydrospeak_hub" / "resources" / "glossary"
OUT = ROOT / "app" / "assets" / "content" / "glossary.json"
HUB_OUT = ROOT / "hub" / "hydrospeak_hub" / "resources" / "glossary.json"

# (英文, 中文, 提示)
CURATED = [
    ("basin", "流域", "水文里通常指流域，不是“盆地”；盆地多用于 Tarim Basin 这类地理名称"),
    ("catchment", "流域；集水区", "与 basin 基本同义，英国、澳洲文献更常用"),
    ("stage", "水位", "river stage 是水位，不是“阶段”"),
    ("discharge", "流量", "河道流量，单位 m³ s⁻¹；不是“排放”"),
    ("streamflow", "径流；河川流量", ""),
    ("runoff", "径流", "runoff generation 产流；surface runoff 地表径流"),
    ("baseflow", "基流", ""),
    ("recession", "退水", "recession curve 退水曲线"),
    ("hydrograph", "（流量）过程线", ""),
    ("routing", "汇流演算", "flow routing / river routing"),
    ("yield", "产水量；产量", "water yield 产水量；crop yield 作物产量"),
    ("recharge", "补给", "groundwater recharge 地下水补给"),
    ("head", "水头", "hydraulic head 水头"),
    ("regime", "情势；状况", "flow regime 径流情势；thermal regime 热状况"),
    ("forcing", "驱动（数据）；强迫", "meteorological forcing 气象驱动数据；radiative forcing 辐射强迫"),
    ("skill", "（预报/模拟）技巧", "forecast skill 预报技巧；skill score 技巧评分"),
    ("lead time", "预见期", "不是“领先时间”"),
    ("ensemble", "集合", "ensemble mean 集合平均"),
    ("reanalysis", "再分析（资料）", "ERA5 是再分析资料"),
    ("downscaling", "降尺度", "statistical / dynamical downscaling 统计/动力降尺度"),
    ("bias correction", "偏差校正", ""),
    ("calibration", "率定", "模型参数率定，不说“校准”"),
    ("validation", "验证", ""),
    ("parameterization", "参数化（方案）", ""),
    ("resolution", "分辨率", "spatial resolution 空间分辨率"),
    ("grid cell", "格点；网格单元", ""),
    ("hindcast", "回报；后报", ""),
    ("projection", "预估", "气候预估，不是“投影”"),
    ("scenario", "情景", "emission scenario 排放情景"),
    ("pathway", "路径", "Shared Socioeconomic Pathways 共享社会经济路径"),
    ("anomaly", "距平；异常", "precipitation anomaly 降水距平"),
    ("climatology", "气候态；多年平均", "也指“气候学”，要看上下文"),
    ("signal", "信号", "climate change signal 气候变化信号"),
    ("attribution", "归因", ""),
    ("teleconnection", "遥相关", ""),
    ("trend", "趋势", ""),
    ("significance", "显著性", "statistically significant 统计显著"),
    ("uncertainty", "不确定性", ""),
    ("spatiotemporal", "时空的", ""),
    ("heterogeneity", "异质性", "spatial heterogeneity 空间异质性"),
    ("alpine", "高山的；高寒（区）", "alpine meadow 高寒草甸"),
    ("active layer thickness", "活动层厚度", ""),
    ("evaporation", "蒸发", "与 evapotranspiration（蒸散发）不同"),
    ("nonstationarity", "非平稳性", ""),
    ("return period", "重现期", ""),
    ("percentile", "百分位", "the 95th percentile 第 95 百分位"),
    ("orographic", "地形（性）的", "orographic precipitation 地形降水"),
    ("windward", "迎风坡（侧）", ""),
    ("leeward", "背风坡（侧）", ""),
    ("westerlies", "西风带", ""),
    ("moisture transport", "水汽输送", ""),
    ("precipitable water", "可降水量", ""),
    ("convection", "对流", ""),
    ("latent heat", "潜热", ""),
    ("sensible heat", "感热", ""),
    ("flux", "通量", "heat flux 热通量"),
    ("albedo", "反照率", ""),
    ("sublimation", "升华", ""),
    ("ablation", "消融", "冰川消融"),
    ("accumulation", "积累", "冰川积累区 accumulation zone"),
    ("mass balance", "物质平衡", "glacier mass balance 冰川物质平衡"),
    ("equilibrium line", "平衡线", "equilibrium-line altitude (ELA) 平衡线高度"),
    ("snow water equivalent", "雪水当量", "SWE"),
    ("interception", "截留", ""),
    ("infiltration", "下渗", ""),
    ("evapotranspiration", "蒸散发", ""),
    ("soil moisture", "土壤水分；土壤湿度", ""),
    ("frozen ground", "冻土", ""),
    ("permafrost", "多年冻土", ""),
    ("seasonally frozen ground", "季节冻土", ""),
    ("active layer", "活动层", ""),
    ("talik", "融区", "多年冻土区中的非冻结层"),
    ("thermokarst", "热融喀斯特", ""),
    ("ground ice", "地下冰", ""),
    ("freeze-thaw", "冻融", "freeze-thaw cycle 冻融循环"),
    ("differentiable", "可微分的", "differentiable model 可微分模型"),
    ("surrogate model", "代理模型", ""),
    ("emulator", "模拟器；仿真器", ""),
    ("gauge", "站点；雨量计", "rain gauge 雨量计；stream gauge 水文站"),
    ("station", "站点", ""),
    ("water tower", "水塔", "Asian Water Tower 亚洲水塔"),
    ("peak water", "峰值水量", "冰川融水达到峰值的时间点"),
    ("drought", "干旱", ""),
    ("flood", "洪水", "flash flood 山洪"),
]


def _base(text: str) -> str:
    """比较用：小写，每个词去掉复数词尾。"""
    out = []
    for w in re.findall(r"[a-z0-9]+", text.lower()):
        if len(w) > 4 and w.endswith("ies"):
            w = w[:-3] + "y"
        elif len(w) > 3 and w.endswith("s") and not w.endswith(("ss", "us", "is")):
            w = w[:-1]
        out.append(w)
    return " ".join(out)


def main() -> None:
    entries: dict = {}
    for en, zh, note in CURATED:
        entries[en.lower()] = {"en": en, "zh": zh, "note": note, "src": "curated"}
    # LitDesk 的分主题术语表是给论文“打主题标签”用的：每行第一个英文别名才是中文术语的译名，
    # 后面的别名只是相关说法（例如 蒸散发 的别名里有 evaporation）。相关说法标为 rel，不当作释义用。
    cjk = re.compile(r"[\u4e00-\u9fff]")
    for path in sorted(SRC.glob("*.csv")):
        topic = path.stem
        with open(path, encoding="utf-8-sig", newline="") as f:
            for row in csv.DictReader(f):
                term = (row.get("term") or "").strip()
                aliases = [a.strip() for a in (row.get("aliases") or "").split("|") if a.strip()]
                zh = term if cjk.search(term) else next((a for a in aliases if cjk.search(a)), "")
                if not zh:
                    continue
                english = [a for a in [term] + aliases
                           if re.fullmatch(r"[A-Za-z][A-Za-z0-9 '\-.]*", a) and not (a.isupper() and len(a) <= 4)]
                if not english:
                    continue
                primary = _base(english[0])
                for a in english:
                    key = a.lower()
                    if key not in entries:
                        e = {"en": a, "zh": zh, "note": "", "src": topic}
                        if _base(a) != primary:
                            e["rel"] = True
                        entries[key] = e
    OUT.parent.mkdir(parents=True, exist_ok=True)
    data = sorted(entries.values(), key=lambda e: e["en"].lower())
    text = json.dumps({"version": 1, "terms": data}, ensure_ascii=False, indent=0)
    for out in (OUT, HUB_OUT):                      # Hub 选生词时用同一份术语表
        out.write_text(text, encoding="utf-8")
        print(f"{len(data)} terms -> {out}")


if __name__ == "__main__":
    main()
