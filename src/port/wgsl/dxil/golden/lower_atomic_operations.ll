; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

@w = external addrspace(3) global i32, align 4

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 1, i32 1, i1 false)
  %2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %3 = icmp eq i32 %2, 0
  br i1 %3, label bb1, label bb2
bb1:
  %4 = atomicrmw xchg i32 addrspace(3)* @w, i32 0 seq_cst
  br label bb2
bb2:
  call void @dx.op.barrier(i32 80, i32 9)
  %5 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 2, i32 0, i32 undef, i32 undef, i32 0)
  %6 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 8, i32 0, i32 undef, i32 undef, i32 1)
  %7 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 0, i32 undef, i32 undef, i32 2)
  %8 = sub i32 0, 2
  %9 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 0, i32 undef, i32 undef, i32 %8)
  %10 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 7, i32 0, i32 undef, i32 undef, i32 3)
  %11 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 6, i32 0, i32 undef, i32 undef, i32 3)
  %12 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 1, i32 0, i32 undef, i32 undef, i32 3)
  %13 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 2, i32 0, i32 undef, i32 undef, i32 3)
  %14 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 3, i32 0, i32 undef, i32 undef, i32 3)
  %15 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 8, i32 0, i32 undef, i32 undef, i32 3)
  %16 = call i32 @dx.op.atomicCompareExchange.i32(i32 79, %dx.types.Handle %0, i32 0, i32 undef, i32 undef, i32 1, i32 2)
  %17 = icmp eq i32 %16, 1
  %18 = atomicrmw add i32 addrspace(3)* @w, i32 1 seq_cst
  %19 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %1, i32 0, i32 0, i32 undef, i32 undef, i32 1)
  %20 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %1, i32 2, i32 12, i32 undef, i32 undef, i32 0)
  call void @dx.op.barrier(i32 80, i32 9)
  %21 = atomicrmw or i32 addrspace(3)* @w, i32 0 seq_cst
  call void @dx.op.barrier(i32 80, i32 9)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare void @dx.op.barrier(i32, i32) #2
declare i32 @dx.op.atomicBinOp.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #3
declare i32 @dx.op.atomicCompareExchange.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #3

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { noduplicate nounwind }
attributes #3 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!16}
!dx.entryPoints = !{!23}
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
!10 = !"s"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !"t"
!14 = !{!0, !9, !13, !1, !0, !0, !11, !8, !8, !8, null}
!15 = !{!12, !14}
!16 = !{null, !15, null, null}
!17 = i64 16
!18 = i32 4
!19 = !{!0, !0, !0}
!20 = !{!1, !17, !18, !19}
!21 = void ()* @main
!22 = !"main"
!23 = !{!21, !22, null, !16, !20}
