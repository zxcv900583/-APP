# 智慧溫濕度監控系統 (Flutter App)

這是一個基於 Flutter 開發的智慧監控系統，能夠透過 MQTT 協定接收 ESP32 的溫濕度資料，並即時控制 LED 狀態。

## 核心功能
* **即時監控**：即時顯示溫濕度數值與變化圖表。
* **LED 控制**：矩陣式按鈕控制遠端 LED (ON/OFF/Flash/Timer)。
* **自動重連**：支援 App 背景喚醒自動重連 MQTT。
* **數據匯出**：支援將歷史紀錄匯出為 CSV 檔案。

## 使用技術
* Flutter / Dart
* MQTT (mqtt_client)
* fl_chart (動態圖表)
* share_plus (檔案分享)

搭配Wokwi線上模擬ESP32 https://wokwi.com/projects/458298760556964865
