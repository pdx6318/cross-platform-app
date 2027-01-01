# -*- coding: utf-8 -*-
"""直播源定时刷新：重新解析咪咕时效地址，更新 live.txt / live.m3u（裸地址无参数，供 TVBox 直连）"""
import json
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed

UA = ("Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/108.0.5359.95 Safari/537.36")
PARSER = "http://192.144.141.22/jx/migu.php?id=%s"

CHANNELS = [
    {"group": "央视频道", "name": "CCTV1", "code": "migu_cctv1"},
    {"group": "央视频道", "name": "CCTV2", "code": "migu_cctv2"},
    {"group": "央视频道", "name": "CCTV3", "code": "migu_cctv3"},
    {"group": "央视频道", "name": "CCTV4", "code": "migu_cctv4"},
    {"group": "央视频道", "name": "CCTV5", "code": "migu_cctv5"},
    {"group": "央视频道", "name": "CCTV5p", "code": "migu_cctv5p"},
    {"group": "央视频道", "name": "CCTV6", "code": "migu_cctv6"},
    {"group": "央视频道", "name": "CCTV7", "code": "migu_cctv7"},
    {"group": "央视频道", "name": "CCTV8", "code": "migu_cctv8"},
    {"group": "央视频道", "name": "CCTV9", "code": "migu_cctv9"},
    {"group": "央视频道", "name": "CCTV10", "code": "migu_cctv10"},
    {"group": "央视频道", "name": "CCTV11", "code": "migu_cctv11"},
    {"group": "央视频道", "name": "CCTV12", "code": "migu_cctv12"},
    {"group": "央视频道", "name": "CCTV13", "code": "migu_cctv13"},
    {"group": "央视频道", "name": "CCTV14", "code": "migu_cctv14"},
    {"group": "央视频道", "name": "CCTV15", "code": "migu_cctv15"},
    {"group": "央视频道", "name": "CCTV17", "code": "migu_cctv17"},
    {"group": "央视频道", "name": "CCTV4欧洲", "code": "migu_cctv4o"},
    {"group": "央视频道", "name": "CCTV4美洲", "code": "migu_cctv4m"},
    {"group": "央视频道", "name": "CGTN-外语记录", "code": "migu_cgtnwy"},
    {"group": "央视频道", "name": "CGTN-阿拉伯语", "code": "migu_cgtnsa"},
    {"group": "央视频道", "name": "CGTN-西班牙语", "code": "migu_cgtnes"},
    {"group": "央视频道", "name": "CGTN-法语", "code": "migu_cgtnfr"},
    {"group": "央视频道", "name": "CGTN-俄语", "code": "migu_cgtnrs"},
    {"group": "央视频道", "name": "CGTN", "code": "migu_cgtn"},
    {"group": "央视频道", "name": "CCTV发现之旅", "code": "migu_fxzl"},
    {"group": "央视频道", "name": "CCTV老故事", "code": "migu_lgs"},
    {"group": "央视频道", "name": "CCTV中学生", "code": "migu_zxs"},
    {"group": "卫视频道", "name": "辽宁卫视", "code": "migu_lnws"},
    {"group": "卫视频道", "name": "宁夏卫视", "code": "migu_nxws"},
    {"group": "卫视频道", "name": "陕西卫视", "code": "migu_sxws"},
    {"group": "卫视频道", "name": "河南卫视", "code": "migu_hnws"},
    {"group": "卫视频道", "name": "江西卫视", "code": "migu_jxws"},
    {"group": "卫视频道", "name": "江苏卫视", "code": "migu_jsws"},
    {"group": "卫视频道", "name": "广东卫视", "code": "migu_gdws"},
    {"group": "卫视频道", "name": "大湾区卫视", "code": "migu_dwqws"},
    {"group": "卫视频道", "name": "东方影视", "code": "migu_dfys"},
    {"group": "卫视频道", "name": "上海新闻综合", "code": "migu_shxwzh"},
    {"group": "卫视频道", "name": "江苏城市", "code": "migu_jscs"},
    {"group": "卫视频道", "name": "江苏综艺", "code": "migu_jszy"},
    {"group": "卫视频道", "name": "江苏影视", "code": "migu_jsys"},
    {"group": "卫视频道", "name": "江苏公共新闻", "code": "migu_jsggxw"},
    {"group": "卫视频道", "name": "江苏国际", "code": "migu_jsgj"},
    {"group": "卫视频道", "name": "江苏教育", "code": "migu_jsjy"},
    {"group": "卫视频道", "name": "江苏体育休闲", "code": "migu_jstyxx"},
    {"group": "卫视频道", "name": "优漫卡通", "code": "migu_ymkt"},
    {"group": "卫视频道", "name": "南京新闻综合", "code": "migu_njxwzh"},
    {"group": "卫视频道", "name": "南京教科", "code": "migu_njkj"},
    {"group": "卫视频道", "name": "南京十八", "code": "migu_njsb"},
    {"group": "卫视频道", "name": "淮安新闻综合", "code": "migu_haxwzh"},
    {"group": "卫视频道", "name": "连云港新闻综合", "code": "migu_lygxwzh"},
    {"group": "卫视频道", "name": "泰州新闻综合", "code": "migu_tzxwzh"},
    {"group": "卫视频道", "name": "宿迁新闻综合", "code": "migu_sqxwzh"},
    {"group": "卫视频道", "name": "徐州新闻综合", "code": "migu_xzxwzh"},
    {"group": "卫视频道", "name": "广东影视", "code": "migu_gdys"},
    {"group": "卫视频道", "name": "嘉佳卡通", "code": "migu_jjkt"},
    {"group": "卫视频道", "name": "高清大片", "code": "migu_gqdp"},
    {"group": "卫视频道", "name": "红色轮播台", "code": "migu_hslbt"},
    {"group": "卫视频道", "name": "经典动画大集合", "code": "migu_jddhdjh"},
    {"group": "卫视频道", "name": "经典香港电影", "code": "migu_jdxgdy"},
    {"group": "卫视频道", "name": "军事迷必看大片", "code": "migu_jsdp"},
    {"group": "卫视频道", "name": "咪咕24小时体育台", "code": "migu_mg24hty"},
    {"group": "卫视频道", "name": "赛事最经典", "code": "migu_sszjd"},
    {"group": "卫视频道", "name": "体坛名栏汇", "code": "migu_ttmlh"},
    {"group": "卫视频道", "name": "金色剧场", "code": "migu_jsjc"},
    {"group": "卫视频道", "name": "乡村振兴", "code": "migu_xczx"},
    {"group": "卫视频道", "name": "幸福中国年", "code": "migu_xfzgn"},
    {"group": "卫视频道", "name": "新片放映厅", "code": "migu_xpfyt"},
    {"group": "卫视频道", "name": "最强综艺趴", "code": "migu_zqzyp"},
    {"group": "卫视频道", "name": "熊猫01高清", "code": "migu_xmpd"},
    {"group": "卫视频道", "name": "熊猫1", "code": "migu_xm1"},
    {"group": "卫视频道", "name": "熊猫2", "code": "migu_xm2"},
    {"group": "卫视频道", "name": "熊猫3", "code": "migu_xm3"},
    {"group": "卫视频道", "name": "熊猫4", "code": "migu_xm4"},
    {"group": "卫视频道", "name": "熊猫5", "code": "migu_xm5"},
    {"group": "卫视频道", "name": "熊猫6", "code": "migu_xm6"},
    {"group": "卫视频道", "name": "熊猫7", "code": "migu_xm7"},
    {"group": "卫视频道", "name": "熊猫8", "code": "migu_xm8"},
    {"group": "卫视频道", "name": "熊猫9", "code": "migu_xm9"},
    {"group": "卫视频道", "name": "熊猫10", "code": "migu_xm10"}
]


def resolve(code):
    req = urllib.request.Request(PARSER % code, headers={"User-Agent": UA})
    try:
        with urllib.request.urlopen(req, timeout=12) as r:
            d = json.loads(r.read().decode())
            if d.get("code") == 200 and d.get("url"):
                return d["url"], None
            return None, str(d.get("msg"))
    except Exception as e:
        return None, str(e)


def main():
    results, errors = {}, []
    with ThreadPoolExecutor(max_workers=10) as ex:
        futs = {ex.submit(resolve, c["code"]): c for c in CHANNELS}
        for fu in as_completed(futs):
            url, err = fu.result()
            if url:
                results[futs[fu]["code"]] = url
            else:
                errors.append((futs[fu]["code"], err))
    print("解析成功:", len(results), "失败:", len(errors), errors[:5])
    if len(results) < len(CHANNELS) // 2:
        raise SystemExit("解析成功率过低，保留旧文件不覆盖")

    groups = []
    for c in CHANNELS:
        if c["group"] not in groups:
            groups.append(c["group"])

    with open("live.txt", "w", encoding="utf-8") as f:
        for g in groups:
            f.write("%s,#genre#\n" % g)
            for c in CHANNELS:
                if c["group"] == g and c["code"] in results:
                    f.write("%s,%s\n" % (c["name"], results[c["code"]]))

    with open("live.m3u", "w", encoding="utf-8") as f:
        f.write("#EXTM3U\n")
        for c in CHANNELS:
            if c["code"] in results:
                f.write('#EXTINF:-1 tvg-group="%s",%s\n%s\n' % (c["group"], c["name"], results[c["code"]]))
    print("已生成 live.txt / live.m3u")


if __name__ == "__main__":
    main()
