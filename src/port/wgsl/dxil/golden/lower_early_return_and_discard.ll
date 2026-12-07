; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = fcmp olt float %0, 0
  br i1 %1, label bb1, label bb2
bb1:
  call void @dx.op.discard(i32 82, i1 true)
  br label bb2
bb2:
  %2 = icmp sgt i32 1, 0
  br i1 %2, label bb3, label bb4
bb3:
  br label bb7
bb4:
  %3 = icmp slt i32 1, -5
  br i1 %3, label bb5, label bb6
bb5:
  br label bb7
bb6:
  br label bb7
bb7:
  %4 = phi i32 [ 1, bb3 ], [ -1, bb5 ], [ 0, bb6 ]
  %5 = sitofp i32 %4 to float
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %5)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.discard(i32, i1) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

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
!9 = !{!8, !0}
!10 = !"LOC"
!11 = i8 9
!12 = i8 0
!13 = !{!1}
!14 = i8 2
!15 = i8 1
!16 = !{!1, !10, !11, !12, !13, !14, !0, !15, !1, !12, !9}
!17 = !{!16}
!18 = i32 15
!19 = !{!8, !18}
!20 = !"SV_Target"
!21 = i8 16
!22 = i8 4
!23 = !{!1, !20, !11, !21, !13, !12, !0, !22, !1, !12, !19}
!24 = !{!23}
!25 = !{!17, !24, null}
!26 = void ()* @fs
!27 = !"fs"
!28 = !{!26, !27, !25, null, null}
