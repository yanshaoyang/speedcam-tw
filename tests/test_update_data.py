import os, sys, unittest
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'scripts'))
import update_data as u

CSV = ("﻿CityName,RegionName,Address,DeptNm,BranchNm,Longitude,Latitude,direct,limit\n"
       "臺北市,大安區,信義路三段100號,臺北市政府警察局,大安分局,121.5400,25.0330,東向西,50\n"
       "臺北市,大安區,信義路三段100號,臺北市政府警察局,大安分局,121.5400,25.0330,東向西,50\n"
       "新北市,板橋區,文化路一段,新北市政府警察局,板橋分局,121.4600,25.0140,雙向,60\n"
       "桃園市,中壢區,錯誤座標,桃園市政府警察局,中壢分局,0,0,南向北,50\n"
       "臺中市,西屯區,經緯度填反,臺中市政府警察局,第六分局,24.1600,120.6400,北往南,70公里\n")

class T(unittest.TestCase):
    def test_heading(self):
        cases = {"南向北": 0, "北向南": 180, "東向西": 270, "西往東": 90, "東南向西北": 315,
                 "北上": 0, "國道1號南下": 180, "往北": 0, "雙向": None, "往台北方向": None,
                 "南向北、北向南": None, "": None, "東行": 90, "北向(區間測速)": 0, "西向（區間測速）": 270,
                 "南向": 180, "介壽路往北": 0, "南北雙向(區間測速)": None, "往大溪方向": None}
        for t, want in cases.items():
            self.assertEqual(u.parse_heading(t), want, t)

    def test_axis(self):
        for text, want in {"南北雙向": 0, "東西雙向(區間測速)": 90, "北南雙向": 0, "雙向": None,
                           "南北雙向兼南下闖紅燈": 0, "往大溪方向": None, "東西向": 90}.items():
            self.assertEqual(u.parse_axis(text), want, text)

    def test_limit(self):
        self.assertEqual(u.parse_limit("50"), 50)
        self.assertEqual(u.parse_limit("70公里"), 70)
        self.assertEqual(u.parse_limit("大型車60小型車70"), 70)
        self.assertEqual(u.parse_limit(""), 0)

    def test_convert_utf8_and_big5(self):
        for raw in (CSV.encode("utf-8"), CSV.lstrip("﻿").encode("cp950")):
            cams, bad = u.convert(u.rows_from_text(u.decode(raw)))
            self.assertEqual(bad, 1)
            self.assertEqual(len(cams), 3)  # 重複的一筆被去掉
            taichung = [c for c in cams if "臺中" in c[4]][0]
            self.assertEqual((taichung[0], taichung[1], taichung[2], taichung[3]), (24.16, 120.64, 70, 180))
            both = [c for c in cams if "板橋" in c[4]][0]
            self.assertEqual((both[3], both[6]), (-1, -1))
            self.assertEqual(taichung[6], -1)

    def test_split_limits(self):
        rows = [{"CityName": "桃園市", "Address": "x", "Longitude": "121.2", "Latitude": "24.9", "direct": "南向60北向70", "limit": "60"}]
        cams, _ = u.convert(rows)
        self.assertEqual(sorted((c[3], c[2]) for c in cams), [(0, 70), (180, 60)])

    def test_json_records(self):
        text = '{"result":{"records":[{"CityName":"臺北市","RegionName":"","Address":"x","Longitude":"121.5","Latitude":"25.0","direct":"南向北","limit":"60"}]}}'
        cams, _ = u.convert(u.rows_from_text(text))
        self.assertEqual(cams[0][:4], [25.0, 121.5, 60, 0])

    def test_find_urls(self):
        meta = {"result": {"distribution": [{"resourceFormat": "CSV", "resourceDownloadUrl": "https://a/x.csv"},
                                            {"resourceFormat": "JSON", "resourceDownloadUrl": "https://a/x.json"}]}}
        self.assertEqual(u.find_urls(meta), [("CSV", "https://a/x.csv"), ("JSON", "https://a/x.json")])

unittest.main(verbosity=1)
