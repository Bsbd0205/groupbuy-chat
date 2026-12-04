package com.groupbuychat.domain.chatroom.repository;

import com.groupbuychat.domain.chatroom.entity.ChatMessage;
import org.springframework.data.domain.Page;
import org.springframework.data.domain.Pageable;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Modifying;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;
import org.springframework.stereotype.Repository;

import java.util.Collection;
import java.util.List;

@Repository
public interface ChatMessageRepository extends JpaRepository<ChatMessage, Long> {

    Long countByChatRoomId(Long chatRoomId);

    // 여러 채팅방의 메시지 수를 쿼리 한 번으로 (목록 N+1 방지). [chatRoomId, count]
    @Query(
            "select m.chatRoomId, count(m) from ChatMessage m where m.chatRoomId in :ids group by m.chatRoomId")
    List<Object[]> countGroupByChatRoomIds(@Param("ids") Collection<Long> ids);

    // 채팅방의 메시지 조회 (최신순)
    Page<ChatMessage> findByChatRoomIdOrderByCreatedAtDesc(Long chatRoomId, Pageable pageable);

    // 최근 메시지 N개 (최신순). 인덱스 (chat_room_id, created_at) 로 바로 찾음
    List<ChatMessage> findByChatRoomIdOrderByCreatedAtDescIdDesc(Long chatRoomId, Pageable pageable);

    // 채팅방 메시지 전체 삭제
    @Modifying
    @Query("DELETE FROM ChatMessage cm WHERE cm.chatRoomId = :chatRoomId")
    void deleteByChatRoomId(@Param("chatRoomId") Long chatRoomId);
}