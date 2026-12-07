; entry cs (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

@w = external addrspace(3) global [4 x i32], align 4

define void @cs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %2 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %4 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %5 = icmp ult i32 %4, 4
  br i1 %5, label bb1, label bb2
bb1:
  %6 = call i32 @dx.op.binary.i32(i32 40, i32 %4, i32 3)
  %7 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %6
  store i32 0, i32 addrspace(3)* %7, align 4
  br label bb2
bb2:
  call void @dx.op.barrier(i32 80, i32 9)
  %8 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 3
  store i32 %1, i32 addrspace(3)* %8, align 4
  call void @dx.op.barrier(i32 80, i32 9)
  call void @dx.op.barrier(i32 80, i32 3)
  call void @dx.op.barrier(i32 80, i32 3)
  call void @dx.op.barrier(i32 80, i32 9)
  %9 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 3
  %10 = load i32, i32 addrspace(3)* %9, align 4
  call void @dx.op.barrier(i32 80, i32 9)
  %11 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 0
  %12 = load i32, i32 addrspace(3)* %11, align 4
  %13 = add i32 %10, %12
  %14 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 2
  %15 = load i32, i32 addrspace(3)* %14, align 4
  %16 = add i32 %13, %15
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 3)
  call void @dx.op.barrier(i32 80, i32 9)
  %18 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %17
  %19 = load i32, i32 addrspace(3)* %18, align 4
  call void @dx.op.barrier(i32 80, i32 9)
  %20 = add i32 %16, %19
  %21 = mul i32 %1, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %21, i32 undef, i32 %20, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.groupId.i32(i32, i32) #1
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.barrier(i32, i32) #2
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #3

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { noduplicate nounwind }
attributes #3 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!20}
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
!15 = i64 16
!16 = i32 4
!17 = !{!16, !0, !0}
!18 = !{!1, !15, !16, !17}
!19 = void ()* @cs
!20 = !{!19, !5, null, !14, !18}
