import 'package:flutter/material.dart';
import 'package:mdsflutter_example/DeviceModel.dart';
import 'package:provider/provider.dart';

import 'package:mdsflutter_example/Device.dart';

import 'AppModel.dart';

class DeviceInteractionWidget extends StatefulWidget {
  final Device device;
  const DeviceInteractionWidget(this.device);

  @override
  State<StatefulWidget> createState() {
    return _DeviceInteractionWidgetState();
  }
}

class _DeviceInteractionWidgetState extends State<DeviceInteractionWidget> {
  late AppModel _appModel;
  late DeviceModel _deviceModel;

  @override
  void initState() {
    super.initState();
    _appModel = Provider.of<AppModel>(context, listen: false);
    _deviceModel = DeviceModel(widget.device.name, widget.device.serial);

    _appModel.onDeviceMdsDisconnected((device) {
      if (device.serial == widget.device.serial) {
        _deviceModel.onDeviceDisconnected();
        // Only navigate away if auto flow is not running
        if (!_deviceModel.autoFlowRunning) {
          Navigator.pop(context);
        }
      }
    });

    _appModel.onDeviceMdsConnected((device) {
      if (device.serial == widget.device.serial) {
        _deviceModel.onDeviceReconnected();
      }
    });
    // Fixed 125 ms connection interval, 0 slave latency and 10*100 ms supervision timeout
    //_deviceModel.setBLEParams(100, 100, 0, 1000);
  }

  void _onHrButtonPressed(DeviceModel deviceModel) {
    if (deviceModel.hrSubscribed) {
      deviceModel.unsubscribeFromHr();
    } else {
      deviceModel.subscribeToHr();
    }
  }

  void _onAutoFlowButtonPressed(DeviceModel deviceModel) {
    if (deviceModel.autoFlowRunning) {
      deviceModel.stopAutoFlow();
    } else {
      deviceModel.startAutoFlow();
    }
  }

  @override
  void dispose() {
    _deviceModel.dispose();
    _appModel.disconnectFromDevice(widget.device);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Device device = widget.device;
    return ChangeNotifierProvider.value(
      value: _deviceModel,
      child: Consumer<DeviceModel>(
        builder: (context, model, child) {
          return Scaffold(
              appBar: AppBar(
                title: Text(device.name!),
              ),
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _autoFlowItem(model),
                  _hrItem(model),
                ],
              ));
        },
      ),
    );
  }

  Widget _hrItem(DeviceModel deviceModel) {
    return Card(
      child: ListTile(
        title: Text("Heart rate"),
        subtitle: Text(deviceModel.hrData),
        trailing: Text(""), //ElevatedButton(
        //child: Text(deviceModel.hrSubscribed ? "Unsubscribe" : "Subscribe"),
        //onPressed: () => _onHrButtonPressed(deviceModel),
        //),
      ),
    );
  }

  Widget _autoFlowItem(DeviceModel deviceModel) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  "Automatic Flow",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                ElevatedButton(
                  child: Text(deviceModel.autoFlowRunning ? "Stop" : "Start"),
                  onPressed: () => _onAutoFlowButtonPressed(deviceModel),
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        deviceModel.autoFlowRunning ? Colors.red : Colors.green,
                  ),
                ),
              ],
            ),
            SizedBox(height: 8),
            Text("Status: ${deviceModel.autoFlowStatus}"),
            if (deviceModel.autoFlowRunning)
              Text("Cycle count: ${deviceModel.cycleCount}"),
            if (deviceModel.remainingTime.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8.0),
                child: Text(
                  "Time remaining: ${deviceModel.remainingTime}",
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.blue,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
