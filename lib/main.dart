import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

void main() => runApp(const MqttApp());

class MqttApp extends StatelessWidget {
  const MqttApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: '溫溼度儀表+LED控制',
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        colorSchemeSeed: Colors.blue,
      ),
      home: const MainScreen(),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

enum WifiState { disconnected, connected, receiving, sending }

// 🌟 核心修正：加入 WidgetsBindingObserver 來監聽 App 是否回到前台
class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  int _currentIndex = 0;

  // --- MQTT 配置 ---
  final String broker = 'mqttgo.io';
  final String topicTemp = 'wokwi/dht/temperature';
  final String topicHumi = 'wokwi/dht/humidity';
  final String topicLed = 'wokwi/led/control';

  MqttServerClient? client;
  String temp = "--";
  String humi = "--";

  bool isMqttConnected = false;
  WifiState _wifiState = WifiState.disconnected;

  DateTime lastMsgTime = DateTime.fromMillisecondsSinceEpoch(0);
  String lastCmdText = "無";
  String currentTime = "";
  Timer? clockTimer;

  // 圖表配置：7 個點
  final int maxDataPoints = 7;
  List<FlSpot> tempSpots = [];
  List<FlSpot> humiSpots = [];
  Map<double, String> tempTimeMap = {};
  Map<double, String> humiTimeMap = {};
  double stepTemp = 0;
  double stepHumi = 0;

  String lastRecordedTemp = "--";
  String lastRecordedHumi = "--";

  final TextEditingController _cmdController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  List<String> chatLogs = [];

  List<List<dynamic>> allHistoryData = [
    ["Timestamp", "Temperature(C)", "Humidity(%)"]
  ];

  @override
  void initState() {
    super.initState();
    // 🌟 註冊生命週期監聽器
    WidgetsBinding.instance.addObserver(this);
    _startClock();
    _connect();
  }

  @override
  void dispose() {
    // 🌟 移除生命週期監聽器
    WidgetsBinding.instance.removeObserver(this);
    clockTimer?.cancel();
    _cmdController.dispose();
    _scrollController.dispose();
    client?.disconnect();
    super.dispose();
  }

  // 🌟 當 App 從背景回到前台時觸發
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      debugPrint("🚀 App 回到前台，檢查 MQTT 連線...");
      if (!isMqttConnected) {
        _connect();
      }
    }
  }

  bool get isEsp32Alive {
    return isMqttConnected && DateTime.now().difference(lastMsgTime).inSeconds < 15;
  }

  void _startClock() {
    clockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (mounted) {
        setState(() {
          currentTime = DateFormat('yyyy 年 MM 月 dd 日   HH 時 : mm 分 : ss 秒').format(DateTime.now());

          if (!isEsp32Alive && _wifiState != WifiState.disconnected) {
            _wifiState = WifiState.disconnected;
          } else if (isEsp32Alive && _wifiState == WifiState.disconnected) {
            _wifiState = WifiState.connected;
          }
        });
      }
    });
  }

  void _flashLed(WifiState state) {
    if (!isEsp32Alive && state != WifiState.sending) return;
    setState(() => _wifiState = state);
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted && isEsp32Alive) {
        setState(() => _wifiState = WifiState.connected);
      }
    });
  }

  void _addLog(String msg, bool isRecv) {
    String timeStr = DateFormat('HH:mm:ss').format(DateTime.now());
    String prefix = isRecv ? "📥 [接收]" : "📤 [發送]";
    setState(() {
      chatLogs.add("[$timeStr] $prefix $msg");
      if (chatLogs.length > 50) chatLogs.removeAt(0);
    });
    Future.delayed(const Duration(milliseconds: 100), () {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  Future<void> _connect() async {
    // 防止重複連線中
    if (client?.connectionStatus?.state == MqttConnectionState.connecting) return;

    // 🌟 核心修正：隨機 Client ID (加入時間毫秒)，防止舊連線占用導致連不上
    String clientId = 'ncut_user_${DateTime.now().millisecondsSinceEpoch}';

    client = MqttServerClient(broker, clientId);
    client!.port = 1883;
    client!.keepAlivePeriod = 20;
    client!.autoReconnect = true;

    client!.onConnected = () {
      if (mounted) {
        setState(() => isMqttConnected = true);
        _addLog("連線成功", true);
      }
      client!.subscribe(topicTemp, MqttQos.atMostOnce);
      client!.subscribe(topicHumi, MqttQos.atMostOnce);
    };

    client!.onDisconnected = () {
      if (mounted) {
        setState(() => isMqttConnected = false);
        _addLog("連線斷開", true);
        // 斷線後 5 秒自動嘗試手動補連
        Future.delayed(const Duration(seconds: 5), () {
          if (mounted && !isMqttConnected) _connect();
        });
      }
    };

    try {
      await client!.connect();
    } catch (e) {
      debugPrint("連線報錯: $e");
      client!.disconnect();
    }

    client!.updates!.listen((List<MqttReceivedMessage<MqttMessage>> c) {
      final MqttPublishMessage recMess = c[0].payload as MqttPublishMessage;
      final String payload = MqttPublishPayload.bytesToStringAsString(recMess.payload.message);

      if (mounted) {
        lastMsgTime = DateTime.now();
        _flashLed(WifiState.receiving);

        setState(() {
          double? parsedValue = double.tryParse(payload);
          String nowStr = DateFormat('HH:mm:ss').format(lastMsgTime);

          if (c[0].topic == topicTemp) {
            temp = payload;
            if (parsedValue != null && temp != lastRecordedTemp) {
              lastRecordedTemp = temp;
              stepTemp++;
              tempTimeMap[stepTemp] = nowStr;
              tempSpots.add(FlSpot(stepTemp, parsedValue));
              if (tempSpots.length > maxDataPoints) {
                tempTimeMap.remove(tempSpots.first.x);
                tempSpots.removeAt(0);
              }
            }
          }
          if (c[0].topic == topicHumi) {
            humi = payload;
            if (parsedValue != null && humi != lastRecordedHumi) {
              lastRecordedHumi = humi;
              stepHumi++;
              humiTimeMap[stepHumi] = nowStr;
              humiSpots.add(FlSpot(stepHumi, parsedValue));
              if (humiSpots.length > maxDataPoints) {
                humiTimeMap.remove(humiSpots.first.x);
                humiSpots.removeAt(0);
              }
              if (temp != "--" && humi != "--") {
                String fullTimeStr = DateFormat('yyyy/MM/dd HH:mm:ss').format(lastMsgTime);
                allHistoryData.add([fullTimeStr, temp, humi]);
              }
            }
          }
        });
      }
    });
  }

  void _sendCommand(String cmd, [String displayStr = ""]) {
    if (isMqttConnected) {
      _flashLed(WifiState.sending);
      final builder = MqttClientPayloadBuilder();
      builder.addString(cmd);
      client!.publishMessage(topicLed, MqttQos.atLeastOnce, builder.payload!);
      _addLog(cmd, false);
      setState(() {
        lastCmdText = displayStr.isNotEmpty ? displayStr : cmd.toUpperCase();
      });
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('未連線！')));
    }
  }

  Future<void> _exportCSV() async {
    if (allHistoryData.length <= 1) return;
    try {
      String csvContent = allHistoryData.map((row) => row.join(',')).join('\n');
      final directory = await getTemporaryDirectory();
      final String filePath = '${directory.path}/Monitor_Report_${DateFormat('MMdd_HHmm').format(DateTime.now())}.csv';
      final File file = File(filePath);
      await file.writeAsString(csvContent);
      await Share.shareXFiles([XFile(filePath)], subject: '溫濕度歷史報表');
    } catch (e) {
      debugPrint("Export failed: $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("溫溼度儀表+LED控制", style: TextStyle(fontWeight: FontWeight.bold)),
        centerTitle: true,
        actions: [
          IconButton(icon: const Icon(Icons.download_rounded), onPressed: _exportCSV),
          Padding(
            padding: const EdgeInsets.only(right: 15),
            child: Row(
              children: [
                Text(isEsp32Alive ? "已連線 " : "斷線 ", style: const TextStyle(fontSize: 12)),
                CircleAvatar(radius: 7, backgroundColor: isMqttConnected ? (isEsp32Alive ? Colors.greenAccent : Colors.orangeAccent) : Colors.redAccent),
              ],
            ),
          )
        ],
      ),
      body: _currentIndex == 0 ? _buildDashboardPage() : _buildLedPage(),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _currentIndex,
        onTap: (index) => setState(() => _currentIndex = index),
        selectedItemColor: Colors.blueAccent,
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.dashboard), label: '溫濕度儀表板'),
          BottomNavigationBarItem(icon: Icon(Icons.grid_view), label: 'LED控制頁面'),
        ],
      ),
    );
  }

  Widget _buildDashboardPage() {
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(15.0),
        child: Column(
          children: [
            Text(currentTime, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white70)),
            const SizedBox(height: 20),
            Row(
              children: [
                _buildDataCard("目前溫度", "$temp°C", Colors.orangeAccent, Icons.thermostat),
                const SizedBox(width: 15),
                _buildDataCard("目前濕度", "$humi%", Colors.lightBlueAccent, Icons.water_drop),
              ],
            ),
            const SizedBox(height: 25),
            _buildFlowChart("溫度變化趨勢 (°C)", tempSpots, tempTimeMap, Colors.orangeAccent, isTemperature: true),
            const SizedBox(height: 20),
            _buildFlowChart("濕度變化趨勢 (% RH)", humiSpots, humiTimeMap, Colors.lightBlueAccent, isHumidity: true),
          ],
        ),
      ),
    );
  }

  Widget _buildLedPage() {
    final List<Map<String, String>> targets = [
      {"name": "全域 (ALL)", "prefix": "all"},
      {"name": "LED 1", "prefix": "1"},
      {"name": "LED 2", "prefix": "2"},
      {"name": "LED 3", "prefix": "3"},
      {"name": "LED 4", "prefix": "4"},
    ];
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(15.0),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(15), border: Border.all(color: Colors.blueGrey)),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.memory, color: Colors.lightBlueAccent),
                const SizedBox(width: 10),
                Text("最後指令: $lastCmdText", style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ]),
            ),
            const SizedBox(height: 20),
            ...targets.map((t) => _buildLedControlRow(t["name"]!, t["prefix"]!)),
            const SizedBox(height: 20),
            const Divider(),
            const Align(alignment: Alignment.centerLeft, child: Text("💬 手動指令終端機")),
            const SizedBox(height: 10),
            Container(
              height: 150,
              decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(10)),
              child: ListView.builder(controller: _scrollController, itemCount: chatLogs.length, itemBuilder: (context, index) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  child: Text(chatLogs[index], style: TextStyle(fontFamily: 'monospace', color: chatLogs[index].contains("📥") ? Colors.lightBlueAccent : Colors.greenAccent)),
                );
              }),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _cmdController,
              decoration: InputDecoration(hintText: "手動指令 (例如: 1on)", suffixIcon: IconButton(icon: const Icon(Icons.send), onPressed: () {
                _sendCommand(_cmdController.text, "手動: ${_cmdController.text}");
                _cmdController.clear();
              })),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLedControlRow(String label, String prefix) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: const Color(0xFF222222), borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(children: [
          _actionBtn("ON", "${prefix}on", Colors.green, label),
          const SizedBox(width: 5),
          _actionBtn("OFF", "${prefix}off", Colors.redAccent, label),
          const SizedBox(width: 5),
          _actionBtn("閃爍", "${prefix}flash", Colors.orange, label),
          const SizedBox(width: 5),
          _actionBtn("5s", "${prefix}timer", Colors.purple, label),
        ]),
      ]),
    );
  }

  Widget _actionBtn(String btnLabel, String cmd, Color color, String targetName) {
    return Expanded(child: ElevatedButton(
      style: ElevatedButton.styleFrom(backgroundColor: color, foregroundColor: Colors.white, padding: EdgeInsets.zero),
      onPressed: isMqttConnected ? () => _sendCommand(cmd, "$targetName $btnLabel") : null,
      child: Text(btnLabel, style: const TextStyle(fontSize: 12)),
    ));
  }

  Widget _buildDataCard(String label, String value, Color color, IconData icon) {
    return Expanded(child: Container(
      padding: const EdgeInsets.symmetric(vertical: 20),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(15), border: Border.all(color: color, width: 2)),
      child: Column(children: [
        Icon(icon, color: color),
        Text(label, style: TextStyle(color: color, fontWeight: FontWeight.bold)),
        Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
      ]),
    ));
  }

  Widget _buildFlowChart(String title, List<FlSpot> spots, Map<double, String> timeMap, Color color, {bool isHumidity = false, bool isTemperature = false}) {
    double? minVal; double? maxVal;
    if (spots.isNotEmpty) {
      minVal = spots.map((s) => s.y).reduce((a, b) => a < b ? a : b);
      maxVal = spots.map((s) => s.y).reduce((a, b) => a > b ? a : b);
    }
    double maxX = spots.isNotEmpty ? spots.last.x : 7;
    double minX = maxX > 7 ? maxX - 6 : 0;
    double calculatedMinY = 0; double calculatedMaxY = 100;
    if (minVal != null && maxVal != null) {
      double buffer = (maxVal - minVal).abs() * 0.2;
      calculatedMinY = minVal - (buffer == 0 ? 10 : buffer);
      calculatedMaxY = maxVal + (buffer == 0 ? 10 : buffer);
    }
    if (isHumidity) {
      if (calculatedMinY < 0) calculatedMinY = 0;
      if (calculatedMaxY > 100) calculatedMaxY = 100;
    } else if (isTemperature) {
      if (calculatedMinY < -40) calculatedMinY = -40;
      if (calculatedMaxY > 80) calculatedMaxY = 80;
    }
    double yInterval = ((calculatedMaxY - calculatedMinY) / 4).abs();
    if (yInterval < 1) yInterval = 1;

    return Container(
      height: 260, padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(color: const Color(0xFF222222), borderRadius: BorderRadius.circular(15)),
      child: Column(children: [
        Text(title, style: TextStyle(color: color, fontWeight: FontWeight.bold)),
        if (spots.isNotEmpty) Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text("Min: ${minVal!.toStringAsFixed(1)}", style: const TextStyle(color: Colors.blueAccent, fontSize: 10)),
          Text("Max: ${maxVal!.toStringAsFixed(1)}", style: const TextStyle(color: Colors.redAccent, fontSize: 10)),
        ]),
        const SizedBox(height: 10),
        Expanded(child: LineChart(LineChartData(
          minX: minX, maxX: maxX, minY: calculatedMinY, maxY: calculatedMaxY,
          gridData: FlGridData(show: true, horizontalInterval: yInterval),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 45, interval: yInterval, getTitlesWidget: (v, m) => Text(v.toStringAsFixed(1), style: const TextStyle(fontSize: 10)))),
            bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, interval: 1, getTitlesWidget: (v, m) => Text(timeMap[v] ?? '', style: const TextStyle(fontSize: 9)))),
          ),
          lineBarsData: [LineChartBarData(spots: spots, isCurved: true, color: color, barWidth: 3, dotData: const FlDotData(show: true))],
        ))),
      ]),
    );
  }
}