// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'worker_model.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class WorkerAdapter extends TypeAdapter<Worker> {
  @override
  final int typeId = 1;

  @override
  Worker read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return Worker(
      id: fields[6] as String?,
      name: fields[0] as String,
      phone: fields[1] as String,
      job: fields[2] as String,
      secondaryPhone: fields[26] as String?,
      whatsappPhone: fields[27] as String?,
      hasMedicalInsurance: fields[4] == null ? false : fields[4] as bool,
      factoryId: fields[5] as String?,
      department: fields[7] == null ? 'flexo' : fields[7] as String,
      canAdd: fields[8] == null ? false : fields[8] as bool,
      canEdit: fields[9] == null ? false : fields[9] as bool,
      canDelete: fields[10] == null ? false : fields[10] as bool,
      email: fields[11] as String?,
      canManageClientsAdd: fields[12] == null ? false : fields[12] as bool,
      canManageClientsEdit: fields[13] == null ? false : fields[13] as bool,
      canManageClientsDelete: fields[14] == null ? false : fields[14] as bool,
      deviceId: fields[15] as String?,
      isDeviceLinked: fields[16] == null ? false : fields[16] as bool,
      canAddWorker: fields[17] == null ? false : fields[17] as bool,
      canEditWorker: fields[18] == null ? false : fields[18] as bool,
      canDeleteWorker: fields[19] == null ? false : fields[19] as bool,
      canReadArchive: fields[20] == null ? false : fields[20] as bool,
      canAddArchive: fields[21] == null ? false : fields[21] as bool,
      canRestoreArchive: fields[22] == null ? false : fields[22] as bool,
      canDeleteArchive: fields[23] == null ? false : fields[23] as bool,
      canAddWorkerAction: fields[24] == null ? false : fields[24] as bool?,
      canIssueJobOrders: fields[25] == null ? false : fields[25] as bool,
      status: fields[28] == null ? 'active' : fields[28] as String,
      terminatedAt: fields[29] as DateTime?,
      terminatedReason: fields[30] as String?,
      terminatedBy: fields[31] as String?,
      previousDepartment: fields[32] as String?,
      transferHistory: (fields[33] as List?)
          ?.map((dynamic e) => (e as Map).cast<String, dynamic>())
          .toList() ??
          [],
    ).._actions = (fields[3] as HiveList?)?.castHiveList();
  }

  @override
  void write(BinaryWriter writer, Worker obj) {
    writer
      ..writeByte(34)
      ..writeByte(0)
      ..write(obj.name)
      ..writeByte(1)
      ..write(obj.phone)
      ..writeByte(2)
      ..write(obj.job)
      ..writeByte(26)
      ..write(obj.secondaryPhone)
      ..writeByte(27)
      ..write(obj.whatsappPhone)
      ..writeByte(3)
      ..write(obj._actions)
      ..writeByte(4)
      ..write(obj.hasMedicalInsurance)
      ..writeByte(5)
      ..write(obj.factoryId)
      ..writeByte(6)
      ..write(obj.id)
      ..writeByte(7)
      ..write(obj.department)
      ..writeByte(8)
      ..write(obj.canAdd)
      ..writeByte(9)
      ..write(obj.canEdit)
      ..writeByte(10)
      ..write(obj.canDelete)
      ..writeByte(11)
      ..write(obj.email)
      ..writeByte(12)
      ..write(obj.canManageClientsAdd)
      ..writeByte(13)
      ..write(obj.canManageClientsEdit)
      ..writeByte(14)
      ..write(obj.canManageClientsDelete)
      ..writeByte(15)
      ..write(obj.deviceId)
      ..writeByte(16)
      ..write(obj.isDeviceLinked)
      ..writeByte(17)
      ..write(obj.canAddWorker)
      ..writeByte(18)
      ..write(obj.canEditWorker)
      ..writeByte(19)
      ..write(obj.canDeleteWorker)
      ..writeByte(20)
      ..write(obj.canReadArchive)
      ..writeByte(21)
      ..write(obj.canAddArchive)
      ..writeByte(22)
      ..write(obj.canRestoreArchive)
      ..writeByte(23)
      ..write(obj.canDeleteArchive)
      ..writeByte(24)
      ..write(obj.canAddWorkerAction)
      ..writeByte(25)
      ..write(obj.canIssueJobOrders)
      ..writeByte(28)
      ..write(obj.status)
      ..writeByte(29)
      ..write(obj.terminatedAt)
      ..writeByte(30)
      ..write(obj.terminatedReason)
      ..writeByte(31)
      ..write(obj.terminatedBy)
      ..writeByte(32)
      ..write(obj.previousDepartment)
      ..writeByte(33)
      ..write(obj.transferHistory);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkerAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
