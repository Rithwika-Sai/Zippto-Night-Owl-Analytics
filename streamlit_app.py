from pathlib import Path
import streamlit as st
import streamlit.components.v1 as components
st.set_page_config(page_title="Zippto Night Owl", layout="wide")
components.html((Path(__file__).parent / "index.html").read_text(encoding="utf-8"), height=1800, scrolling=True)
