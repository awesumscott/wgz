; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = call i32 @dx.op.loadInput.i32(i32 4, i32 2, i32 0, i8 0, i32 undef)
  %7 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %8 = extractvalue %dx.types.CBufRet.i32 %7, 0
  %9 = add i32 %6, %8
  %10 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 0, i32 undef)
  %11 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 1, i32 undef)
  %12 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 2, i32 undef)
  %13 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 3, i32 undef)
  %14 = fadd float %1, %10
  %15 = fadd float %2, %11
  %16 = fadd float %3, %12
  %17 = fadd float 1, %13
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %14)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %16)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %17)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.i32(i32 5, i32 2, i32 0, i8 0, i32 %9)
  call void @dx.op.storeOutput.f32(i32 5, i32 3, i32 0, i8 0, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2
declare void @dx.op.storeOutput.i32(i32, i32, i32, i8, i32) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!48}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = i32 7
!17 = !{!15, !16}
!18 = !"LOC"
!19 = i8 9
!20 = i8 0
!21 = !{!1}
!22 = i8 3
!23 = !{!1, !18, !19, !20, !21, !20, !0, !22, !1, !20, !17}
!24 = !{!15, !15}
!25 = !{!0}
!26 = i8 2
!27 = !{!0, !18, !19, !20, !25, !20, !0, !26, !0, !20, !24}
!28 = !{!15, !0}
!29 = i32 2
!30 = !"SV_VertexID"
!31 = i8 5
!32 = i8 1
!33 = !{!29, !30, !31, !32, !21, !20, !0, !32, !29, !20, !28}
!34 = i32 15
!35 = !{!15, !34}
!36 = !{!29}
!37 = i8 4
!38 = !{!15, !18, !19, !20, !36, !20, !0, !37, !15, !20, !35}
!39 = !{!23, !27, !33, !38}
!40 = !"SV_Position"
!41 = !{!1, !40, !19, !22, !21, !37, !0, !37, !1, !20, !35}
!42 = !{!0, !18, !19, !20, !21, !26, !0, !26, !0, !20, !24}
!43 = !{!29, !18, !31, !20, !25, !32, !0, !32, !29, !20, !28}
!44 = !{!15, !18, !19, !20, !36, !31, !0, !32, !15, !20, !28}
!45 = !{!41, !42, !43, !44}
!46 = !{!39, !45, null}
!47 = void ()* @vs
!48 = !{!47, !5, !46, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 2, i32 0, i8 0, i32 undef)
  %8 = call float @dx.op.loadInput.f32(i32 4, i32 3, i32 0, i8 0, i32 undef)
  %9 = call i32 @dx.op.loadInput.i32(i32 4, i32 4, i32 0, i8 0, i32 undef)
  %10 = icmp ne i32 %9, 0
  %11 = uitofp i32 %7 to float
  br i1 %10, label bb1, label bb2
bb1:
  br label bb2
bb2:
  %12 = phi float [ 0, bb0 ], [ 0.5, bb1 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %8)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %12)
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
!dx.entryPoints = !{!48}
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
!33 = i32 17
!34 = !{!30, !31, !24, !32, !14, !26, !0, !26, !33, !16, !22}
!35 = !{!17, !21, !27, !29, !34}
!36 = !"SV_Target"
!37 = i8 16
!38 = !{!1, !36, !12, !37, !14, !16, !0, !15, !1, !16, !10}
!39 = !"SV_Depth"
!40 = i8 17
!41 = i32 -1
!42 = i8 -1
!43 = !{!0, !39, !12, !40, !14, !16, !0, !26, !41, !42, !22}
!44 = !{!38, !43}
!45 = !{!35, !44, null}
!46 = void ()* @fs
!47 = !"fs"
!48 = !{!46, !47, !45, null, null}
