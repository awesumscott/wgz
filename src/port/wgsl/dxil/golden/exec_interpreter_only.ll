; entry main (compute)
%struct.ByteAddressBuffer = type { i32 }
%cbuffer.u = type { [1 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }
%dx.types.Dimensions = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 1, i1 false)
  %2 = or i1 false, false
  %3 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %4 = extractvalue %dx.types.CBufRet.f32 %3, 0
  %5 = fmul float 0, %4
  %6 = call %dx.types.Dimensions @dx.op.getDimensions(i32 72, %dx.types.Handle %1, i32 undef)
  %7 = extractvalue %dx.types.Dimensions %6, 0
  %8 = udiv i32 %7, 4
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare %dx.types.Dimensions @dx.op.getDimensions(i32, %dx.types.Handle, i32) #0

attributes #0 = { nounwind readonly }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!19}
!dx.entryPoints = !{!26}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %cbuffer.u* undef
!10 = !"u"
!11 = i32 16
!12 = !{!1, !9, !10, !1, !1, !0, !11, null}
!13 = %struct.ByteAddressBuffer* undef
!14 = !"rt"
!15 = i32 11
!16 = !{!1, !13, !14, !1, !0, !0, !15, !1, null}
!17 = !{!16}
!18 = !{!12}
!19 = !{!17, null, !18, null}
!20 = i64 16
!21 = i32 4
!22 = !{!0, !0, !0}
!23 = !{!1, !20, !21, !22}
!24 = void ()* @main
!25 = !"main"
!26 = !{!24, !25, null, !19, !23}
