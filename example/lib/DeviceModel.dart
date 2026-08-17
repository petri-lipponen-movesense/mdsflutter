import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:keep_screen_on/keep_screen_on.dart';
import 'package:path_provider/path_provider.dart';
import 'package:file_save_directory/file_save_directory.dart';

import 'package:flutter/foundation.dart';
import 'package:mdsflutter/Mds.dart';
import 'package:path/path.dart' as p;

class DeviceModel extends ChangeNotifier {
  // Configuration constants
  static const double loggingDurationMinutes = 60; // Duration to log HR data in each cycle
  static const int betweenCyclesDelaySeconds = 30*60; // Delay between cycles
  String? _serial;
  String? _name;

  String? get name => _name;
  String? get serial => _serial;

  // Automatic flow state
  bool _autoFlowRunning = false;
  String _autoFlowLogFilePath = "";
  String _autoFlowStatus = "Not running";
  Timer? _loggingTimer;
  Timer? _countdownTimer;
  int _cycleCount = 0;
  int _remainingSeconds = 0;

  bool get autoFlowRunning => _autoFlowRunning;
  String get autoFlowStatus => _autoFlowStatus;
  int get cycleCount => _cycleCount;
  String get remainingTime {
    if (_remainingSeconds <= 0) return "";
    int hours = _remainingSeconds ~/ 3600;
    int minutes = (_remainingSeconds % 3600) ~/ 60;
    int seconds = _remainingSeconds % 60;
    return "${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}";
  }

  StreamSubscription? _accSubscription;
  StreamSubscription? _ecgSubscription;
  String _accelerometerData = "";
  String _ecgData = "";
  bool _ecgOld = false;
  bool _accOld = false;
  int _ecgMissingNotifs = 0;
  int _accMissingNotifs = 0;
  bool get ecgOld => _ecgOld;
  bool get accOld => _accOld;
  int get ecgMissingNotifs => _ecgMissingNotifs;
  int get accMissingNotifs => _accMissingNotifs;
  String get accelerometerData => _accelerometerData;
  String get ecgData => _ecgData;
  bool get accelerometerSubscribed => _accSubscription != null;
  bool get ecgSubscribed => _ecgSubscription != null;

  StreamSubscription? _hrSubscription;
  String _hrData = "";
  String get hrData => _hrData;
  bool get hrSubscribed => _hrSubscription != null;

  bool _ledStatus = false;
  bool get ledStatus => _ledStatus;

  String _temperature = "";
  String get temperature => _temperature;
  var _origBleParams;
  DeviceModel(this._name, this._serial);

  @override
  void dispose() {
    _accSubscription?.cancel();
    _hrSubscription?.cancel();
    _ecgSubscription?.cancel();
    _loggingTimer?.cancel();
    _countdownTimer?.cancel();
    stopAutoFlow();
    super.dispose();
  }

  void subscribeToHr() {
    _hrData = "";
    _hrSubscription = MdsAsync.subscribe(
            Mds.createSubscriptionUri(_serial!, "/Meas/HR"), "{}")
        .listen((event) {
      _onNewHrData(event);
    });
    notifyListeners();
  }

  void setBLEParams(int connectionIntervalMin, int connectionIntervalMax, int slaveLatency, int supervisionTimeout) async {

    _origBleParams = await MdsAsync.get(
            Mds.createRequestUri(_serial!, "/Comm/BLE/Peers/0/Params"), "{}");
    debugPrint("Original BLE params: $_origBleParams");
    
    var params = {
      "min_conn_interval": connectionIntervalMin,
      "max_conn_interval": connectionIntervalMax,
      "slave_latency": slaveLatency,
      "sup_timeout": supervisionTimeout
    };

    var putobj = {"params":params};

    await MdsAsync.put(
            Mds.createRequestUri(_serial!, "/Comm/BLE/Peers/0/Params"), jsonEncode(putobj));

    notifyListeners();
  }

  void _onNewHrData(dynamic hrData) {
    Map<String, dynamic> body = hrData["Body"];
    num hr = body["average"];
    _hrData = hr.toStringAsFixed(1) + " bpm";
    debugPrint("Received new HR data: $_hrData");
    notifyListeners();
  }

  void unsubscribeFromHr() {
    if (_hrSubscription != null) {
      _hrSubscription!.cancel();
    }
    _hrSubscription = null;
    notifyListeners();
  }

  void switchLed() {
    debugPrint("switchLed()");
    Map<String, bool> contract = new Map<String, bool>();
    contract["isOn"] = !_ledStatus;
    MdsAsync.put(Mds.createRequestUri(_serial!, "/Component/Led"),
            jsonEncode(contract))
        .then((value) {
      debugPrint("switchLed then: $value");
      _ledStatus = !_ledStatus;
      notifyListeners();
    });
  }

  void getTemperature() async {
    debugPrint("getTemperature()");
    MdsAsync.get(Mds.createRequestUri(_serial!, "/Meas/Temp"), "{}")
        .then((value) {
      debugPrint("getTemperature value: $value");
      double kelvin = value["Measurement"];
      double temperatureVal = kelvin - 273.15;
      _temperature = temperatureVal.toStringAsFixed(1) + " C";
      notifyListeners();
    });
  }

  // Automatic flow methods
  void startAutoFlow() async {
    if (_autoFlowRunning) {
      debugPrint("Auto flow already running");
      return;
    }
    
    // Prepare sensor:
    await _setUTCTime();
    await _eraseLogbookData();

    _autoFlowRunning = true;
    final directory = await getExternalStorageDirectory();
    debugPrint("External storage directory: $directory");

    _autoFlowLogFilePath = "${directory?.path}/auto_flow_log_${DateTime.now().toIso8601String()}.txt";
    debugPrint("Auto flow log file: $_autoFlowLogFilePath");

    KeepScreenOn.turnOn();
    _cycleCount = 0;
    _updateAutoFlowStatus("Starting automatic flow...");
    _runAutoFlowCycle();
  }

  void stopAutoFlow() async {
    _autoFlowRunning = false;
    _loggingTimer?.cancel();
    _loggingTimer = null;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _remainingSeconds = 0;
    KeepScreenOn.turnOff();
    unsubscribeFromHr();
    _updateAutoFlowStatus("Stopped");
    debugPrint("Auto flow stopped");
    try {
      final logfile = File(_autoFlowLogFilePath);
      debugPrint("Log file size: ${logfile.lengthSync()} bytes. Starting media scan...");
      
      final result = await FileSaveDirectory.instance.saveFile(
        fileName: p.basename(_autoFlowLogFilePath),
        fileBytes: logfile.readAsBytesSync(),
        location: SaveLocation.downloads, // or SaveLocation.documents, SaveLocation.music, SaveLocation.videos, SaveLocation.appDocuments
        openAfterSave: false,
      );
      debugPrint('Log save successful. Result: $result');
    } catch (e) {
      debugPrint('Log save failed: $e');
    }
    _autoFlowLogFilePath = "";
  }

  void onDeviceReconnected() {
    debugPrint("Device reconnected, checking if auto flow needs HR resubscription");
    if (_autoFlowRunning && _loggingTimer != null) {
      // We're in the middle of a logging cycle, resubscribe to HR
      _updateAutoFlowStatus("Reconnected - Resubscribing to HR...");
      subscribeToHr();
    }
  }

  void onDeviceDisconnected() {
    debugPrint("Device disconnected");
  }

  void _updateAutoFlowStatus(String status) {
    _autoFlowStatus = status;
    notifyListeners();
    debugPrint("Auto flow status: $status");
    var logoutput = "${DateTime.now().toIso8601String()}: $status";
    if (_autoFlowLogFilePath.isNotEmpty) {
      File logFile = File(_autoFlowLogFilePath);
      logFile.writeAsStringSync(logoutput + "\n", mode: FileMode.append, flush: true);
    }
  }

  Future<void> _runAutoFlowCycle() async {
    if (!_autoFlowRunning) return;

    _cycleCount++;
    _updateAutoFlowStatus("Cycle #$_cycleCount - Step 1: Configuring datalogger...");

    try {
      // Step 0: Get system energy
      await _getSystemEnergy();

      await Future.delayed(Duration(seconds: 5)); // Small delay to make otii report easier to read

      // Step 1: Configure datalogger
      await _configureDatalogger();
      
      if (!_autoFlowRunning) return;
      _updateAutoFlowStatus("Cycle #$_cycleCount - Step 2: Starting datalogger...");

      // Step 2: Start datalogger
      await _startDatalogger();
      
      if (!_autoFlowRunning) return;
      _updateAutoFlowStatus("Cycle #$_cycleCount - Step 3: Subscribing to HR...");

      // Step 3: Subscribe to HR
      subscribeToHr();
      
      if (!_autoFlowRunning) return;
      _updateAutoFlowStatus("Cycle #$_cycleCount - Logging for $loggingDurationMinutes minutes...");

      // Step 4: Wait for logging duration
      _remainingSeconds = (loggingDurationMinutes * 60).toInt(); // Convert minutes to seconds
      notifyListeners();
      
      // Start countdown timer that updates every second
      _countdownTimer = Timer.periodic(Duration(seconds: 1), (timer) {
        if (!_autoFlowRunning || _remainingSeconds <= 0) {
          timer.cancel();
          return;
        }
        _remainingSeconds--;
        notifyListeners();
      });
      
      _loggingTimer = Timer(Duration(seconds: (loggingDurationMinutes * 60).toInt()), () async {
        if (!_autoFlowRunning) return;
        _countdownTimer?.cancel();
        _remainingSeconds = 0;
        await _finishLoggingCycle();
      });

    } catch (e) {
      debugPrint("Error in auto flow cycle: $e");
      _updateAutoFlowStatus("Error in cycle #$_cycleCount: $e");
      // Wait 10 seconds before retrying
      Timer(Duration(seconds: 10), () {
        if (_autoFlowRunning) {
          _runAutoFlowCycle();
        }
      });
    }
  }

  Future<void> _finishLoggingCycle() async {
    _countdownTimer?.cancel();
    _remainingSeconds = 0;
    notifyListeners();
    
    try {
      _updateAutoFlowStatus("Cycle #$_cycleCount - Step 4: Stopping datalogger...");
            
      // Unsubscribe from HR before stopping datalogger
      unsubscribeFromHr();

      // Stop logging
      await _stopDatalogger();

      await Future.delayed(Duration(seconds: 5)); // Small delay to make otii report easier to read

      // Get system energy
      await _getSystemEnergy();

      await Future.delayed(Duration(seconds: 5)); // Small delay to make otii report easier to read

      if (!_autoFlowRunning) return;
      _updateAutoFlowStatus("Cycle #$_cycleCount - Step 5: Fetching logbook data...");

      // Step 5: Fetch logbook data
      await _fetchLogbookData();
      
      if (!_autoFlowRunning) return;
      _updateAutoFlowStatus("Cycle #$_cycleCount - Step 6: Erasing logbook data...");

      // Step 6: Erase logbook data
      await _eraseLogbookData();
      
      if (!_autoFlowRunning) return;
      
      // Wait a bit before starting next cycle
      _updateAutoFlowStatus("Cycle #$_cycleCount completed. Starting next cycle in $betweenCyclesDelaySeconds seconds...");
      Timer(Duration(seconds: betweenCyclesDelaySeconds), () {
        if (_autoFlowRunning) {
          _runAutoFlowCycle();
        }
      });

    } catch (e) {
      debugPrint("Error finishing logging cycle: $e");
      _updateAutoFlowStatus("Error finishing cycle #$_cycleCount: $e");
      // Wait 10 seconds before retrying
      Timer(Duration(seconds: 10), () {
        if (_autoFlowRunning) {
          _runAutoFlowCycle();
        }
      });
    }
  }

  Future<void> _configureDatalogger() async {
    debugPrint("Configuring datalogger...");
    
    // Add HR to configuration
    // {\"dataEntries\":{\"dataEntry\":[{\"path\":\"/Meas/IMU9/13\"}]}}
    final hrConfig = {
      "config": {
        "dataEntries": {
          "dataEntry": [
          {"path": "/Meas/IMU9/52" },
          {"path": "/Meas/HR" },
          ]
        }
      }
    };
    
    await MdsAsync.put(
      Mds.createRequestUri(_serial!, "/Mem/DataLogger/Config"),
      jsonEncode(hrConfig)
    );
    
    debugPrint("Datalogger configured with IMU9 and HR");
  }

  Future<void> _startDatalogger() async {
    debugPrint("Checking datalogger state before starting...");
    final currentState = await MdsAsync.get(
      Mds.createRequestUri(_serial!, "/Mem/DataLogger/State"),
      "{}"
    );
    debugPrint("Current datalogger state: $currentState");

    debugPrint("Starting datalogger...");
    await MdsAsync.put(
      Mds.createRequestUri(_serial!, "/Mem/DataLogger/State"),
      "{\"newState\": 3}"
    );
    debugPrint("Datalogger started");
  }

  Future<void> _stopDatalogger() async {
    // Get current datalogger state before stopping to check if it was running
    debugPrint("Checking datalogger state before stopping...");
    final currentState = await MdsAsync.get(
      Mds.createRequestUri(_serial!, "/Mem/DataLogger/State"),
      "{}"
    );
    debugPrint("Current datalogger state: $currentState");

    if (currentState == 2) 
    {
      _updateAutoFlowStatus("Datalogger is not running, skipping stop command.");
      final battState = await MdsAsync.get(
        Mds.createRequestUri(_serial!, "/System/States/1"),
        "{}"
      );
      _updateAutoFlowStatus("Battery low state: $battState");
      return;
    }
    else {
      debugPrint("Stopping datalogger...");
      await MdsAsync.put(
        Mds.createRequestUri(_serial!, "/Mem/DataLogger/State"),
        "{\"newState\": 2}"
      );
      debugPrint("Datalogger stopped");
    }
  }

  Future<void> _fetchLogbookData() async {
    debugPrint("Fetching logbook data...");
    
    // Get logbook entries
    final logbookEntries = await MdsAsync.get(
      Mds.createRequestUri(_serial!, "/Mem/Logbook/Entries"),
      "{}"
    );
    
    debugPrint("Logbook entries: $logbookEntries");
    
    // Fetch data for each entry
    if (logbookEntries != null && logbookEntries is Map) {
      final elements = logbookEntries["elements"];
      if (elements != null && elements is List) {
        for (var entry in elements) {
          if (!_autoFlowRunning) break;
          
          final logId = entry["Id"];
          if (logId > 1)
          {
            break;
          } 

          debugPrint("Fetching data for log ID: $logId");

          // Fetch the log data
          final getDataUri = "suunto://MDS/Logbook/$serial/ById/$logId/Data";
          //final strGetLogDataParameters = "{\"ToFile\": \"data_${_cycleCount}_$logId.json\"}";
          final logData = await MdsAsync.get(
            getDataUri,
            "{}"
          );

          // Read the fetched log data file to json object
          // var file = File("${(await getApplicationSupportDirectory()).path}/data_${_cycleCount}_$logId.json");
          // final logDataStr = await file.readAsString();
          // debugPrint("file size: ${file.lengthSync()} bytes");
          // final logData = jsonDecode(logDataStr);

          final samples = logData["Samples"];
          final lastSample = samples.last;
          final lastIMU9 = lastSample["MeasIMU9"];
          final lastTimestamp = lastIMU9["Timestamp"];
          final timediff = lastTimestamp - samples.first["MeasIMU9"]["Timestamp"];
          _updateAutoFlowStatus("Cycle #$_cycleCount - Fetched log data for logId $logId (size: ${logData.toString().length} bytes). timediff: ${timediff/1000/60} min");
        }
      }
    }
    
    debugPrint("Logbook data fetched");
  }

  Future<void> _eraseLogbookData() async {
    debugPrint("Erasing logbook data...");
    await MdsAsync.del(
      Mds.createRequestUri(_serial!, "/Mem/Logbook/Entries"),
      "{}"
    );
    debugPrint("Logbook data erased");
  }

  Future<void> _getSystemEnergy() async {
    debugPrint("Getting system energy...");
    final energy = await MdsAsync.get(
      Mds.createRequestUri(_serial!, "/System/Energy"),
      "{}"
    );
    _updateAutoFlowStatus("Cycle #$_cycleCount - GET System/Energy: $energy");
  }
  
  Future<void> _setUTCTime() async {
    debugPrint("Setting UTC time on device...");
    final now = DateTime.now().toUtc();
    final utctime = now.microsecondsSinceEpoch;
    await MdsAsync.put(
      Mds.createRequestUri(_serial!, "/Time"),
      "{\"value\": $utctime}"
    );
    debugPrint("UTC time set to ${now.toIso8601String()}");
  }
}
