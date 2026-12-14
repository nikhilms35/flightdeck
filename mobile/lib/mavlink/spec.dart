/// Field and message descriptions used by the generic MAVLink codec.
/// The concrete tables live in defs.dart, generated from pymavlink.
library;

enum FT { u8, i8, char, u16, i16, u32, i32, u64, i64, f32, f64 }

int ftSize(FT t) => switch (t) {
      FT.u8 || FT.i8 || FT.char => 1,
      FT.u16 || FT.i16 => 2,
      FT.u32 || FT.i32 || FT.f32 => 4,
      FT.u64 || FT.i64 || FT.f64 => 8,
    };

class FieldSpec {
  final String name;
  final FT type;

  /// 0 for a scalar, otherwise the array length (char arrays decode to a String).
  final int arrayLen;
  const FieldSpec(this.name, this.type, this.arrayLen);

  int get size => ftSize(type) * (arrayLen == 0 ? 1 : arrayLen);
}

class MsgSpec {
  final String name;
  final int id;
  final int crcExtra;

  /// In wire order (sorted by type size, extensions last), as pymavlink's ordered_fieldnames.
  final List<FieldSpec> fields;
  const MsgSpec(this.name, this.id, this.crcExtra, this.fields);

  int get length => fields.fold(0, (a, f) => a + f.size);
}
