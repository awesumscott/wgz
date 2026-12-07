; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.Dimensions = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = alloca [3 x i32], align 4
  %1 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 0
  store i32 0, i32* %1, align 4
  %2 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 1
  store i32 0, i32* %2, align 4
  %3 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 2
  store i32 0, i32* %3, align 4
  %4 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %5 = call %dx.types.Dimensions @dx.op.getDimensions(i32 72, %dx.types.Handle %4, i32 undef)
  %6 = extractvalue %dx.types.Dimensions %5, 0
  %7 = sub i32 %6, 4
  %8 = udiv i32 %7, 4
  %9 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 0
  %10 = load i32, i32* %9, align 4
  %11 = add i32 7, %10
  %12 = sitofp i32 %11 to float
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %4, i32 4, i32 undef, float %12, float undef, float undef, float undef, i8 1)
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %4, i32 0, i32 undef, i32 %8, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.Dimensions @dx.op.getDimensions(i32, %dx.types.Handle, i32) #0
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #1
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #1

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!21}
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
!10 = !"st"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 16
!16 = i32 4
!17 = !{!0, !0, !0}
!18 = !{!1, !15, !16, !17}
!19 = void ()* @main
!20 = !"main"
!21 = !{!19, !20, null, !14, !18}
