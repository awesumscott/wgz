; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.fouri32 = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %3 = call i32 @dx.op.waveGetLaneCount(i32 112)
  %4 = uitofp i32 %1 to float
  %5 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 0, i8 1)
  %6 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 1, i8 1)
  %7 = add i32 %5, %6
  %8 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 2, i8 1)
  %9 = add i32 %7, %8
  %10 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 3, i8 1)
  %11 = add i32 %9, %10
  %12 = call i32 @dx.op.waveActiveBit.i32(i32 120, i32 %1, i8 0)
  %13 = add i32 %11, %12
  %14 = call i32 @dx.op.waveActiveBit.i32(i32 120, i32 %1, i8 1)
  %15 = add i32 %13, %14
  %16 = call i32 @dx.op.waveActiveBit.i32(i32 120, i32 %1, i8 2)
  %17 = add i32 %15, %16
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 0, i32 undef, i32 %17, i32 undef, i32 undef, i32 undef, i8 1)
  %18 = call float @dx.op.waveActiveOp.f32(i32 119, float %4, i8 0, i8 0)
  %19 = fcmp oeq float %18, %18
  %20 = select i1 %19, float %18, float 0
  %21 = call float @dx.op.binary.f32(i32 35, float %20, float 0)
  %22 = call float @dx.op.binary.f32(i32 36, float %21, float 4294967000)
  %23 = fptoui float %22 to i32
  %24 = fcmp oge float %20, 4294967300
  %25 = select i1 %24, i32 -1, i32 %23
  %26 = call float @dx.op.waveActiveOp.f32(i32 119, float %4, i8 1, i8 0)
  %27 = fcmp oeq float %26, %26
  %28 = select i1 %27, float %26, float 0
  %29 = call float @dx.op.binary.f32(i32 35, float %28, float 0)
  %30 = call float @dx.op.binary.f32(i32 36, float %29, float 4294967000)
  %31 = fptoui float %30 to i32
  %32 = fcmp oge float %28, 4294967300
  %33 = select i1 %32, i32 -1, i32 %31
  %34 = add i32 %25, %33
  %35 = call float @dx.op.waveActiveOp.f32(i32 119, float %4, i8 2, i8 0)
  %36 = fcmp oeq float %35, %35
  %37 = select i1 %36, float %35, float 0
  %38 = call float @dx.op.binary.f32(i32 35, float %37, float 0)
  %39 = call float @dx.op.binary.f32(i32 36, float %38, float 4294967000)
  %40 = fptoui float %39 to i32
  %41 = fcmp oge float %37, 4294967300
  %42 = select i1 %41, i32 -1, i32 %40
  %43 = add i32 %34, %42
  %44 = call float @dx.op.waveActiveOp.f32(i32 119, float %4, i8 3, i8 0)
  %45 = fcmp oeq float %44, %44
  %46 = select i1 %45, float %44, float 0
  %47 = call float @dx.op.binary.f32(i32 35, float %46, float 0)
  %48 = call float @dx.op.binary.f32(i32 36, float %47, float 4294967000)
  %49 = fptoui float %48 to i32
  %50 = fcmp oge float %46, 4294967300
  %51 = select i1 %50, i32 -1, i32 %49
  %52 = add i32 %43, %51
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 4, i32 undef, i32 %52, i32 undef, i32 undef, i32 undef, i8 1)
  %53 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 2, i8 0)
  %54 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 -1, i8 2, i8 0)
  %55 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 3, i8 0)
  %56 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 -1, i8 3, i8 0)
  %57 = add i32 %53, %56
  %58 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 0, i8 0)
  %59 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 -1, i8 0, i8 0)
  %60 = add i32 %57, %58
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 8, i32 undef, i32 %60, i32 undef, i32 undef, i32 undef, i8 1)
  %61 = call i32 @dx.op.wavePrefixOp.i32(i32 121, i32 %1, i8 0, i8 1)
  %62 = add i32 %61, %1
  %63 = call i32 @dx.op.wavePrefixOp.i32(i32 121, i32 %1, i8 0, i8 1)
  %64 = add i32 %62, %63
  %65 = call i32 @dx.op.wavePrefixOp.i32(i32 121, i32 %1, i8 1, i8 1)
  %66 = mul i32 %65, %1
  %67 = add i32 %64, %66
  %68 = call i32 @dx.op.wavePrefixOp.i32(i32 121, i32 %1, i8 1, i8 1)
  %69 = add i32 %67, %68
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 12, i32 undef, i32 %69, i32 undef, i32 undef, i32 undef, i8 1)
  %70 = icmp ult i32 %1, 100
  %71 = call i1 @dx.op.waveAllTrue(i32 114, i1 %70)
  %72 = icmp eq i32 %2, 1
  %73 = call i1 @dx.op.waveAnyTrue(i32 113, i1 %72)
  %74 = call i1 @dx.op.waveIsFirstLane(i32 110)
  %75 = icmp ult i32 %2, 3
  %76 = call %dx.types.fouri32 @dx.op.waveActiveBallot(i32 116, i1 %75)
  %77 = extractvalue %dx.types.fouri32 %76, 0
  %78 = extractvalue %dx.types.fouri32 %76, 1
  %79 = extractvalue %dx.types.fouri32 %76, 2
  %80 = extractvalue %dx.types.fouri32 %76, 3
  br i1 %71, label bb1, label bb2
bb1:
  br label bb2
bb2:
  %81 = phi i1 [ %71, bb0 ], [ %73, bb1 ]
  br i1 %81, label bb3, label bb4
bb3:
  br label bb4
bb4:
  %82 = phi i1 [ %81, bb2 ], [ %74, bb3 ]
  %83 = select i1 %82, i32 1, i32 0
  %84 = add i32 %77, %83
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 16, i32 undef, i32 %84, i32 undef, i32 undef, i32 undef, i8 1)
  %85 = call i32 @dx.op.waveReadLaneFirst.i32(i32 118, i32 %1)
  %86 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 2)
  %87 = add i32 %85, %86
  %88 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 %2)
  %89 = add i32 %87, %88
  %90 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %91 = xor i32 %90, 1
  %92 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 %91)
  %93 = add i32 %89, %92
  %94 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %95 = sub i32 %94, 1
  %96 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 %95)
  %97 = add i32 %93, %96
  %98 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %99 = add i32 %98, 2
  %100 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 %99)
  %101 = add i32 %97, %100
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 20, i32 undef, i32 %101, i32 undef, i32 undef, i32 undef, i8 1)
  %102 = call i32 @dx.op.quadReadLaneAt.i32(i32 122, i32 %1, i32 1)
  %103 = add i32 %3, %102
  %104 = call i32 @dx.op.quadOp.i32(i32 123, i32 %1, i8 0)
  %105 = add i32 %103, %104
  %106 = call i32 @dx.op.quadOp.i32(i32 123, i32 %1, i8 1)
  %107 = add i32 %105, %106
  %108 = call i32 @dx.op.quadOp.i32(i32 123, i32 %1, i8 2)
  %109 = add i32 %107, %108
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 24, i32 undef, i32 %109, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.waveGetLaneIndex(i32) #2
declare i32 @dx.op.waveGetLaneCount(i32) #2
declare i32 @dx.op.waveActiveOp.i32(i32, i32, i8, i8) #2
declare i32 @dx.op.waveActiveBit.i32(i32, i32, i8) #2
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2
declare float @dx.op.waveActiveOp.f32(i32, float, i8, i8) #2
declare float @dx.op.binary.f32(i32, float, float) #1
declare i32 @dx.op.wavePrefixOp.i32(i32, i32, i8, i8) #2
declare i1 @dx.op.waveAllTrue(i32, i1) #2
declare i1 @dx.op.waveAnyTrue(i32, i1) #2
declare i1 @dx.op.waveIsFirstLane(i32) #2
declare %dx.types.fouri32 @dx.op.waveActiveBallot(i32, i1) #2
declare i32 @dx.op.waveReadLaneFirst.i32(i32, i32) #2
declare i32 @dx.op.waveReadLaneAt.i32(i32, i32, i32) #2
declare i32 @dx.op.quadReadLaneAt.i32(i32, i32, i32) #2
declare i32 @dx.op.quadOp.i32(i32, i32, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"out"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 524304
!16 = i32 4
!17 = i32 64
!18 = !{!17, !0, !0}
!19 = !{!1, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %5 = fdiv float 1, %4
  %6 = uitofp i32 %0 to float
  %7 = call float @dx.op.quadOp.f32(i32 123, float %1, i8 0)
  %8 = call float @dx.op.waveActiveOp.f32(i32 119, float %2, i8 3, i8 0)
  %9 = call float @dx.op.waveActiveOp.f32(i32 119, float %3, i8 0, i8 0)
  %10 = call float @dx.op.waveActiveOp.f32(i32 119, float %5, i8 0, i8 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %8)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %9)
  ret void
}

declare i32 @dx.op.waveGetLaneIndex(i32) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare float @dx.op.quadOp.f32(i32, float, i8) #0
declare float @dx.op.waveActiveOp.f32(i32, float, i8, i8) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #0

attributes #0 = { nounwind }
attributes #1 = { nounwind readnone }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!28}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = !{!17}
!19 = !"SV_Target"
!20 = i8 16
!21 = !{!1, !19, !12, !20, !14, !16, !0, !15, !1, !16, !10}
!22 = !{!21}
!23 = !{!18, !22, null}
!24 = i64 524288
!25 = !{!1, !24}
!26 = void ()* @fs
!27 = !"fs"
!28 = !{!26, !27, !23, null, !25}
