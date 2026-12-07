; entry vs (vertex)
define void @vs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %5 = call i32 @dx.op.loadInput.i32(i32 4, i32 2, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 0, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 1, i32 undef)
  %8 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 2, i32 undef)
  %9 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 3, i32 undef)
  %10 = fadd float %0, %6
  %11 = fadd float %1, %7
  %12 = fadd float %2, %8
  %13 = fadd float 1, %9
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %10)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %12)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %13)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %3)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %4)
  call void @dx.op.storeOutput.i32(i32 5, i32 2, i32 0, i8 0, i32 %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 3, i32 0, i8 0, float 1)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1
declare void @dx.op.storeOutput.i32(i32, i32, i32, i8, i32) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!41}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 7
!10 = !{!8, !9}
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!1}
!15 = i8 3
!16 = !{!1, !11, !12, !13, !14, !13, !0, !15, !1, !13, !10}
!17 = !{!8, !8}
!18 = !{!0}
!19 = i8 2
!20 = !{!0, !11, !12, !13, !18, !13, !0, !19, !0, !13, !17}
!21 = !{!8, !0}
!22 = i32 2
!23 = !"SV_VertexID"
!24 = i8 5
!25 = i8 1
!26 = !{!22, !23, !24, !25, !14, !13, !0, !25, !22, !13, !21}
!27 = i32 15
!28 = !{!8, !27}
!29 = !{!22}
!30 = i8 4
!31 = !{!8, !11, !12, !13, !29, !13, !0, !30, !8, !13, !28}
!32 = !{!16, !20, !26, !31}
!33 = !"SV_Position"
!34 = !{!1, !33, !12, !15, !14, !30, !0, !30, !1, !13, !28}
!35 = !{!0, !11, !12, !13, !14, !19, !0, !19, !0, !13, !17}
!36 = !{!22, !11, !24, !13, !18, !25, !0, !25, !22, !13, !21}
!37 = !{!8, !11, !12, !13, !29, !24, !0, !25, !8, !13, !21}
!38 = !{!34, !35, !36, !37}
!39 = !{!32, !38, null}
!40 = void ()* @vs
!41 = !{!40, !5, !39, null, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = call i32 @dx.op.loadInput.i32(i32 4, i32 2, i32 0, i8 0, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 0, i32 undef)
  %8 = call i32 @dx.op.loadInput.i32(i32 4, i32 4, i32 0, i8 0, i32 undef)
  %9 = icmp ne i32 %8, 0
  %10 = uitofp i32 %6 to float
  br i1 %9, label bb1, label bb2
bb1:
  br label bb2
bb2:
  %11 = phi float [ 0, bb0 ], [ 0.5, bb1 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %10)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %11)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!47}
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
!18 = !{!8, !8}
!19 = !"LOC"
!20 = i8 2
!21 = !{!0, !19, !12, !16, !14, !20, !0, !20, !0, !16, !18}
!22 = !{!8, !0}
!23 = i32 2
!24 = i8 5
!25 = !{!0}
!26 = i8 1
!27 = !{!23, !19, !24, !16, !25, !26, !0, !26, !23, !16, !22}
!28 = !{!23}
!29 = !{!8, !19, !12, !16, !28, !24, !0, !26, !8, !16, !22}
!30 = i32 4
!31 = !"SV_IsFrontFace"
!32 = i8 13
!33 = !{!30, !31, !24, !32, !14, !26, !0, !26, !30, !16, !22}
!34 = !{!17, !21, !27, !29, !33}
!35 = !"SV_Target"
!36 = i8 16
!37 = !{!1, !35, !12, !36, !14, !16, !0, !15, !1, !16, !10}
!38 = !"SV_Depth"
!39 = i8 17
!40 = i32 -1
!41 = i8 -1
!42 = !{!0, !38, !12, !39, !14, !16, !0, !26, !40, !41, !22}
!43 = !{!37, !42}
!44 = !{!34, !43, null}
!45 = void ()* @fs
!46 = !"fs"
!47 = !{!45, !46, !44, null, null}
