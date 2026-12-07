; entry fs (fragment)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  br label bb1
bb1:
  %2 = phi i32 [ 0, bb0 ], [ %12, bb6 ]
  %3 = phi i32 [ 0, bb0 ], [ %11, bb6 ]
  %4 = icmp ult i32 %2, 3
  %5 = xor i1 %4, true
  br i1 %5, label bb2, label bb3
bb2:
  br label bb7
bb3:
  %6 = uitofp i32 %2 to float
  %7 = fmul float %6, 0.5
  %8 = fcmp ogt float %7, %1
  br i1 %8, label bb4, label bb5
bb4:
  call void @dx.op.discard(i32 82, i1 true)
  br label bb5
bb5:
  %9 = add i32 %2, 1
  %10 = mul i32 %2, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %10, i32 undef, i32 %9, i32 undef, i32 undef, i32 undef, i8 1)
  %11 = add i32 %3, 1
  br label bb6
bb6:
  %12 = add i32 %2, 1
  br label bb1
bb7:
  %13 = uitofp i32 %3 to float
  %14 = fcmp olt float %1, 0.5
  br i1 %14, label bb8, label bb9
bb8:
  call void @dx.op.discard(i32 82, i1 true)
  br label bb9
bb9:
  %15 = fmul float %1, 2
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %13)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare void @dx.op.discard(i32, i1) #2
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!37}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"o"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"LOC"
!18 = i8 9
!19 = i8 0
!20 = !{!1}
!21 = i8 2
!22 = i8 1
!23 = !{!1, !17, !18, !19, !20, !21, !0, !22, !0, !19, !16}
!24 = !{!23}
!25 = i32 15
!26 = !{!15, !25}
!27 = !"SV_Target"
!28 = i8 16
!29 = i8 4
!30 = !{!1, !27, !18, !28, !20, !19, !0, !29, !1, !19, !26}
!31 = !{!30}
!32 = !{!24, !31, null}
!33 = i64 16
!34 = !{!1, !33}
!35 = void ()* @fs
!36 = !"fs"
!37 = !{!35, !36, !32, !14, !34}
